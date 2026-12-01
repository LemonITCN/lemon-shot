#include "Update/Worker.h"

#include <knownfolders.h>
#include <shlobj.h>

#include <cstdarg>
#include <cstdio>
#include <cstring>

#include "Translate/Http.h"
#include "Util/Api.h"
#include "Util/Log.h"
#include "Util/Util.h"
#include "lemonshot_extras.h"

namespace ls {
namespace update {

namespace {

const DWORD kManifestTimeoutMs = 15000;
const DWORD kStallMs = 60000;           // 下载时 60 秒没有新数据算卡住，换来源
const size_t kMaxManifest = 1u << 20;
const size_t kMaxSignature = 4096;
const DWORD kMaxLogBytes = 256 * 1024;
const char kNoCache[] = "Cache-Control: no-cache\nPragma: no-cache";

INIT_ONCE g_logOnce = INIT_ONCE_STATIC_INIT;
CRITICAL_SECTION g_logLock;
std::wstring *g_logDir = nullptr;  // 堆上分配：进程退出时后台线程可能还在写日志，不随静态析构释放
void (*g_echo)(const char *) = nullptr;

BOOL CALLBACK InitLog(PINIT_ONCE, PVOID, PVOID *) {
    InitializeCriticalSection(&g_logLock);
    g_logDir = new std::wstring();
    return TRUE;
}

void EnsureLog() { InitOnceExecuteOnce(&g_logOnce, &InitLog, nullptr, nullptr); }

std::string Hex(const uint8_t *p, size_t n) {
    static const char d[] = "0123456789abcdef";
    std::string s;
    s.reserve(n * 2);
    for (size_t i = 0; i < n; ++i) {
        s += d[p[i] >> 4];
        s += d[p[i] & 15];
    }
    return s;
}

std::string UrlFor(int source, int kind, const Manifest *m) {
    ls_update_info info;
    std::memset(&info, 0, sizeof info);
    if (m) {
        snprintf(info.version, sizeof info.version, "%s", m->version.c_str());
        snprintf(info.tag, sizeof info.tag, "%s", m->tag.c_str());
        snprintf(info.asset_name, sizeof info.asset_name, "%s", m->assetName.c_str());
    }
    char *u = ls_update_url(source, kind, m ? &info : nullptr);
    std::string s = u ? u : "";
    if (u) ls_free(u);
    return s;
}

// 小文件取进内存（清单、签名）
bool FetchSmall(const std::string &url, size_t cap, std::string &out, std::string &why, volatile LONG *cancel) {
    out.clear();
    http::GetOptions opt;
    opt.userAgent = UserAgent();
    opt.headers = kNoCache;
    opt.connectTimeoutMs = kManifestTimeoutMs;
    opt.receiveTimeoutMs = kManifestTimeoutMs;
    bool tooBig = false;
    opt.onResponse = [](int status, int64_t) { return status == 200; };
    opt.onData = [&](const char *d, size_t n) {
        if (cancel && *cancel) return false;
        if (out.size() + n > cap) {
            tooBig = true;
            return false;
        }
        out.append(d, n);
        return true;
    };
    http::GetResult r = http::Get(url, opt);
    if (r.error) {
        why = Format("网络错误 %lu %s", r.error, Narrow(r.errorText).c_str());
        return false;
    }
    if (r.status != 200) {
        why = Format("HTTP %d", r.status);
        return false;
    }
    if (tooBig) {
        why = "内容过大";
        return false;
    }
    if (!r.complete) {
        why = "已取消";
        return false;
    }
    return true;
}

void DeleteTree(const std::wstring &dir) {
    // 防御：不删「.」「..」结尾的路径、不删盘符根
    std::wstring last = PathName(dir);
    if (last.empty() || last == L"." || last == L".." || dir.size() <= 3) return;
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW(PathJoin(dir, L"*").c_str(), &fd);
    if (h != INVALID_HANDLE_VALUE) {
        do {
            std::wstring n = fd.cFileName;
            if (n == L"." || n == L"..") continue;
            std::wstring p = PathJoin(dir, n);
            if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
                if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) DeleteTree(p);
                RemoveDirectoryW(p.c_str());
            } else {
                if (fd.dwFileAttributes & FILE_ATTRIBUTE_READONLY) SetFileAttributesW(p.c_str(), FILE_ATTRIBUTE_NORMAL);
                DeleteFileW(p.c_str());
            }
        } while (FindNextFileW(h, &fd));
        FindClose(h);
    }
    RemoveDirectoryW(dir.c_str());
}

// 版本目录名：数字开头、只含数字和点（「.」「..」也只含点，必须排除，否则「只留当前版本」会删到更新目录本身和上一级）
bool LooksLikeVersion(const std::wstring &s) {
    if (s.empty() || s.size() > 30 || s[0] < L'0' || s[0] > L'9') return false;
    for (wchar_t c : s)
        if (!((c >= L'0' && c <= L'9') || c == L'.')) return false;
    return true;
}

// 更新目录下的版本子目录
std::vector<std::wstring> VersionDirs(const std::wstring &root) {
    std::vector<std::wstring> v;
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW(PathJoin(root, L"*").c_str(), &fd);
    if (h == INVALID_HANDLE_VALUE) return v;
    do {
        if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) continue;
        std::wstring n = fd.cFileName;
        if (LooksLikeVersion(n)) v.push_back(n);
    } while (FindNextFileW(h, &fd));
    FindClose(h);
    return v;
}

bool WriteManifestCopy(const std::wstring &dir, const Manifest &m) {
    bool a = WriteFileAtomic(PathJoin(dir, L"latest.json"), m.raw.data(), m.raw.size());
    bool b = WriteFileAtomic(PathJoin(dir, L"latest.json.sig"), m.sig.data(), m.sig.size());
    return a && b;
}

}  // namespace

const char *ErrorKey(Error e) {
    switch (e) {
    case kErrVerify: return "update.error.verify";
    case kErrDisk: return "update.error.disk";
    case kErrInstall: return "update.error.install";
    default: return "update.error.network";
    }
}

const char *ErrorName(Error e) {
    switch (e) {
    case kErrNone: return "ok";
    case kErrVerify: return "verify";
    case kErrDisk: return "disk";
    case kErrInstall: return "install";
    default: return "network";
    }
}

const char *AssetKey() {
#if defined(__aarch64__) || defined(_M_ARM64)
    return "windows-arm64";
#elif defined(__x86_64__) || defined(_M_X64)
    return "windows-x64";
#else
    return "windows-x86";
#endif
}

const wchar_t *ArchName() {
#if defined(__aarch64__) || defined(_M_ARM64)
    return L"ARM64";
#elif defined(__x86_64__) || defined(_M_X64)
    return L"x64";
#else
    return L"x86";
#endif
}

std::wstring UserAgent() {
    return FormatW(L"LemonShot/%ls (Windows %lu.%lu.%lu; %ls)", Widen(ls_version_full()).c_str(), api::OsMajor(), api::OsMinor(),
                   api::OsBuild(), ArchName());
}

std::wstring UpdatesDir() {
    // 端到端测试可用环境变量指到临时目录（与 Mac 端一致），免得碰到本机真正的更新目录
    wchar_t env[MAX_PATH] = {};
    DWORD n = GetEnvironmentVariableW(L"LEMONSHOT_UPDATE_DIR", env, MAX_PATH);
    if (n > 0 && n < MAX_PATH) return std::wstring(env, n);
    std::wstring exeDir = ExeDir();
    if (FileExists(PathJoin(exeDir, L"portable"))) return PathJoin(PathJoin(exeDir, L"data"), L"updates");
    std::wstring local = KnownFolder(FOLDERID_LocalAppData);
    if (local.empty()) local = PathJoin(TempDir(), L"LemonShot");
    return PathJoin(PathJoin(local, L"LemonShot"), L"updates");
}

void SetLogDir(const std::wstring &dir) {
    EnsureLog();
    EnterCriticalSection(&g_logLock);
    *g_logDir = dir;
    LeaveCriticalSection(&g_logLock);
}

void SetLogEcho(void (*echo)(const char *line)) {
    EnsureLog();
    EnterCriticalSection(&g_logLock);
    g_echo = echo;
    LeaveCriticalSection(&g_logLock);
}

void ULog(const char *fmt, ...) {
    EnsureLog();
    char msg[1536];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(msg, sizeof msg, fmt, ap);
    va_end(ap);
    if (n < 0) return;
    LS_LOG("update: %s", msg);
    SYSTEMTIME st;
    GetLocalTime(&st);
    char line[1600];
    int ln = snprintf(line, sizeof line, "%04d-%02d-%02d %02d:%02d:%02d %s\r\n", st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute,
                      st.wSecond, msg);
    if (ln < 0) return;
    if (ln >= (int)sizeof line) ln = (int)sizeof line - 1;
    EnterCriticalSection(&g_logLock);
    if (g_echo) g_echo(msg);
    if (!g_logDir->empty() && EnsureDir(*g_logDir)) {
        std::wstring path = PathJoin(*g_logDir, L"update.log");
        WIN32_FILE_ATTRIBUTE_DATA fad;
        bool reset = GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &fad) &&
                     (fad.nFileSizeHigh || fad.nFileSizeLow > kMaxLogBytes);
        HANDLE h = CreateFileW(path.c_str(), reset ? GENERIC_WRITE : FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                               reset ? CREATE_ALWAYS : OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (h != INVALID_HANDLE_VALUE) {
            DWORD w;
            WriteFile(h, line, (DWORD)ln, &w, nullptr);
            CloseHandle(h);
        }
    }
    LeaveCriticalSection(&g_logLock);
}

Env MakeEnv(const char *lang) {
    Env e;
    e.dir = UpdatesDir();
    e.current = ls_version_full();
    e.assetKey = AssetKey();
    e.lang = lang && *lang ? lang : "zh-Hans";
    return e;
}

std::vector<std::wstring> SplitNotes(const std::string &notes) {
    std::vector<std::wstring> v;
    for (const std::string &l : Split(notes, '\n')) {
        std::wstring w = Trim(Widen(l));
        if (!w.empty()) v.push_back(w);
    }
    return v;
}

bool Parse(const Env &env, const std::string &raw, const std::string &sig, Manifest &out) {
    ls_update_info info;
    int r = ls_update_parse(raw.data(), raw.size(), sig.c_str(), nullptr, env.current.c_str(), env.assetKey.c_str(), env.lang.c_str(),
                            &info);
    bool ok = r == LS_UPDATE_NEWER || r == LS_UPDATE_CURRENT || r == LS_UPDATE_NO_ASSET;
    if (ok) {
        out.raw = raw;
        out.sig = sig;
        out.verdict = r;
        out.version = info.version;
        out.tag = info.tag;
        out.assetName = info.asset_name;
        out.sha256 = info.asset_sha256;
        out.size = info.asset_size;
        out.notes = info.notes ? info.notes : "";
    } else {
        out.verdict = r;
    }
    ls_update_info_free(&info);
    return ok;
}

CheckResult Check(const Env &env, volatile LONG *cancel) {
    CheckResult res;
    bool sawNetwork = false, sawVerify = false;
    int count = ls_update_source_count();
    for (int src = 0; src < count; ++src) {
        if (cancel && *cancel) break;
        std::string murl = UrlFor(src, LS_UPDATE_URL_MANIFEST, nullptr);
        std::string surl = UrlFor(src, LS_UPDATE_URL_SIGNATURE, nullptr);
        if (murl.empty() || surl.empty()) continue;
        std::string raw, sig, why;
        if (!FetchSmall(murl, kMaxManifest, raw, why, cancel)) {
            ULog("检查：来源 %d %s 失败：%s", src, murl.c_str(), why.c_str());
            sawNetwork = true;
            continue;
        }
        if (!FetchSmall(surl, kMaxSignature, sig, why, cancel)) {
            ULog("检查：来源 %d %s 失败：%s", src, surl.c_str(), why.c_str());
            sawNetwork = true;
            continue;
        }
        sig = std::string(sig.c_str());  // 签名是 base64 文本：截掉可能混进来的 \0
        Manifest m;
        if (!Parse(env, raw, sig, m)) {
            ULog("检查：来源 %d 清单%s，不认", src, m.verdict == LS_UPDATE_BAD_SIGNATURE ? "验签没通过" : "格式不对");
            sawVerify = true;
            continue;
        }
        m.source = src;
        const char *verdict = m.verdict == LS_UPDATE_NEWER ? "有新版本" : (m.verdict == LS_UPDATE_CURRENT ? "已是最新" : "清单里没有本平台安装包");
        ULog("检查：来源 %d %s → %s %s（当前 %s，%s）", src, murl.c_str(), m.version.c_str(), verdict, env.current.c_str(),
             env.assetKey.c_str());
        res.m = m;
        return res;
    }
    // 有来源连不上就报网络错误；所有来源都连上了但清单都不认才报校验失败
    res.error = sawNetwork || !sawVerify ? kErrNetwork : kErrVerify;
    if (cancel && *cancel) ULog("检查：已取消");
    return res;
}

bool VerifyFile(const std::wstring &path, int64_t size, const std::string &sha256Hex) {
    WIN32_FILE_ATTRIBUTE_DATA fad;
    if (!GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &fad)) return false;
    int64_t actual = ((int64_t)fad.nFileSizeHigh << 32) | fad.nFileSizeLow;
    if (actual != size) return false;
    std::string data;
    if (!ReadFileBytes(path, data) || (int64_t)data.size() != size) return false;
    uint8_t digest[32];
    ls_sha256(data.data(), data.size(), digest);
    return Hex(digest, 32) == sha256Hex;
}

DownloadResult Download(const Env &env, const Manifest &m, volatile LONG *cancel, const std::function<void(int)> &progress) {
    DownloadResult res;
    std::wstring wver = Widen(m.version);
    std::wstring dir = PathJoin(env.dir, wver);
    if (!EnsureDir(dir)) {
        ULog("下载：建不了目录 %s（%lu）", Narrow(dir).c_str(), GetLastError());
        res.error = kErrDisk;
        return res;
    }
    // 只留最新一个版本的目录（下好之后再删别的：下载失败时上次下好的那个还能用）
    auto keepOnlyThis = [&]() {
        for (const std::wstring &d : VersionDirs(env.dir))
            if (d != wver) DeleteTree(PathJoin(env.dir, d));
    };
    std::wstring final = PathJoin(dir, Widen(m.assetName));
    std::wstring part = final + L".part";
    if (FileExists(final) && VerifyFile(final, m.size, m.sha256)) {
        WriteManifestCopy(dir, m);
        keepOnlyThis();
        ULog("下载：%s 已经下好并核对过", m.assetName.c_str());
        res.file = final;
        return res;
    }
    DeleteFileW(final.c_str());

    std::vector<int> order;
    int count = ls_update_source_count();
    if (m.source >= 0 && m.source < count) order.push_back(m.source);
    for (int s = 0; s < count; ++s)
        if (s != m.source) order.push_back(s);

    Error last = kErrNetwork;
    for (int src : order) {
        if (cancel && *cancel) break;
        std::string url = UrlFor(src, LS_UPDATE_URL_ASSET, &m);
        if (url.empty()) continue;
        HANDLE f = CreateFileW(part.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (f == INVALID_HANDLE_VALUE) {
            ULog("下载：建不了 %s（%lu）", Narrow(part).c_str(), GetLastError());
            res.error = kErrDisk;
            return res;
        }
        int64_t got = 0;
        int lastPercent = -1;
        bool writeFailed = false, tooBig = false;
        DWORD writeErr = 0;
        http::GetOptions opt;
        opt.userAgent = UserAgent();
        opt.connectTimeoutMs = kManifestTimeoutMs;
        opt.receiveTimeoutMs = kStallMs;
        opt.onResponse = [](int status, int64_t) { return status == 200; };
        opt.onData = [&](const char *d, size_t n) {
            if (cancel && *cancel) return false;
            if (got + (int64_t)n > m.size) {
                tooBig = true;
                return false;
            }
            DWORD w = 0;
            if (!WriteFile(f, d, (DWORD)n, &w, nullptr) || w != n) {
                writeErr = GetLastError();
                writeFailed = true;
                return false;
            }
            got += (int64_t)n;
            int pct = m.size > 0 ? (int)(got * 100 / m.size) : 0;
            if (pct != lastPercent) {
                lastPercent = pct;
                if (progress) progress(pct);
            }
            return true;
        };
        double t0 = NowSeconds();
        http::GetResult r = http::Get(url, opt);
        CloseHandle(f);
        if (writeFailed) {
            ULog("下载：写 %s 失败（%lu）", Narrow(part).c_str(), writeErr);
            DeleteFileW(part.c_str());
            res.error = kErrDisk;
            return res;
        }
        if (cancel && *cancel) {
            DeleteFileW(part.c_str());
            break;
        }
        if (r.error || r.status != 200 || !r.complete) {
            std::string why = r.error ? Format("网络错误 %lu %s", r.error, Narrow(r.errorText).c_str())
                                      : (tooBig ? std::string("比清单里的大") : Format("HTTP %d", r.status));
            ULog("下载：来源 %d %s 失败：%s（已收 %lld 字节，%.1f 秒）", src, url.c_str(), why.c_str(), (long long)got,
                 NowSeconds() - t0);
            DeleteFileW(part.c_str());
            last = tooBig ? kErrVerify : kErrNetwork;
            continue;
        }
        if (got != m.size || !VerifyFile(part, m.size, m.sha256)) {
            ULog("下载：来源 %d %s 核对没通过（%lld / %lld 字节）", src, url.c_str(), (long long)got, (long long)m.size);
            DeleteFileW(part.c_str());
            last = kErrVerify;
            continue;
        }
        // 杀毒软件可能正扫着刚写完的文件：改名被拒时稍等再试
        bool moved = false;
        for (int attempt = 0; attempt < 10 && !moved; ++attempt) {
            moved = MoveFileExW(part.c_str(), final.c_str(), MOVEFILE_REPLACE_EXISTING) != FALSE;
            if (!moved && GetLastError() != ERROR_SHARING_VIOLATION && GetLastError() != ERROR_ACCESS_DENIED) break;
            if (!moved) Sleep(300);
        }
        if (!moved) {
            ULog("下载：改名 %s 失败（%lu）", Narrow(final).c_str(), GetLastError());
            DeleteFileW(part.c_str());
            res.error = kErrDisk;
            return res;
        }
        if (!WriteManifestCopy(dir, m)) ULog("下载：清单存不进版本目录（%lu），下次启动要重新下载", GetLastError());
        keepOnlyThis();
        ULog("下载：来源 %d %s 完成，%lld 字节，%.1f 秒，SHA-256 核对通过", src, url.c_str(), (long long)got, NowSeconds() - t0);
        res.file = final;
        return res;
    }
    if (cancel && *cancel) ULog("下载：已取消");
    res.error = last;
    return res;
}

bool FindReady(const Env &env, Manifest &best, std::wstring &bestFile) {
    bool found = false;
    std::wstring bestDir;
    for (const std::wstring &d : VersionDirs(env.dir)) {
        std::wstring dir = PathJoin(env.dir, d);
        std::string ver = Narrow(d);
        if (ls_version_compare(ver.c_str(), env.current.c_str()) <= 0) {
            ULog("启动：删掉不比当前新的 %s", ver.c_str());
            DeleteTree(dir);
            continue;
        }
        std::string raw, sig;
        Manifest m;
        bool ok = ReadFileBytes(PathJoin(dir, L"latest.json"), raw) && ReadFileBytes(PathJoin(dir, L"latest.json.sig"), sig);
        if (ok) {
            sig = std::string(sig.c_str());
            ok = Parse(env, raw, sig, m) && m.verdict == LS_UPDATE_NEWER && m.version == ver;
        }
        std::wstring file = ok ? PathJoin(dir, Widen(m.assetName)) : std::wstring();
        if (ok) ok = VerifyFile(file, m.size, m.sha256);
        if (!ok) {
            ULog("启动：%s 没下完或核对不过，删掉", ver.c_str());
            DeleteTree(dir);
            continue;
        }
        if (found && ls_version_compare(m.version.c_str(), best.version.c_str()) <= 0) {
            DeleteTree(dir);
            continue;
        }
        if (found) DeleteTree(bestDir);
        found = true;
        best = m;
        bestFile = file;
        bestDir = dir;
    }
    if (found) ULog("启动：%s 已下载并核对过，直接进入「已准备好」", best.version.c_str());
    return found;
}

}  // namespace update
}  // namespace ls
