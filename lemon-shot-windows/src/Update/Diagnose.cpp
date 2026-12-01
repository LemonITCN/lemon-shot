// --diagnose-update [--apply <exe 路径>] [--no-relaunch]：无界面走一遍自动更新（端到端测试用，docs/testing.md）。
// 按 LEMONSHOT_UPDATE_BASE / LEMONSHOT_UPDATE_PUBKEY 环境变量（没设时用正式来源）检查 → 下载 → 校验 →（可选）替换。
// 和界面一样：开发构建（ls_version_is_release() 为 0）发现新版本只报「不能自动替换」，不下载。
// --apply 只替换给定的 exe（可以是正在运行的自己），不走管理员权限。
// 输出：标准输出。被重定向（管道、文件）时直接写 UTF-8；否则附加到父进程的控制台（cmd、PowerShell 里直接运行时）。
// 最后一行固定是 result=<ok|up-to-date|unsupported|network|verify|disk|install>。
// 退出码（与 Mac 端一致，docs/update.md 7）：0 = 新版本已下载并核对（给了 --apply 时也替换好了），2 = 已是最新，
// 1 = 出错或不能自动替换（开发构建）。
#include <windows.h>

#include <cstdarg>
#include <cstdio>
#include <string>

#include "Update/Install.h"
#include "Update/Update.h"
#include "Update/Worker.h"
#include "Util/Util.h"
#include "lemonshot_extras.h"

namespace ls {
namespace update {

namespace {

HANDLE g_out = nullptr;
bool g_console = false;

void WriteLine(const char *utf8) {
    if (!g_out || g_out == INVALID_HANDLE_VALUE) return;
    std::string line = std::string(utf8) + "\r\n";
    if (g_console) {
        std::wstring w = Widen(line);
        DWORD n = 0;
        WriteConsoleW(g_out, w.c_str(), (DWORD)w.size(), &n, nullptr);
    } else {
        DWORD n = 0;
        WriteFile(g_out, line.data(), (DWORD)line.size(), &n, nullptr);
    }
}

void Print(const char *fmt, ...) {
    char buf[2048];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    if (n >= 0) WriteLine(buf);
}

void Echo(const char *line) {
    std::string s = std::string("log: ") + line;
    WriteLine(s.c_str());
}

int Finish(Error e) {
    Print("result=%s", ErrorName(e));
    return e == kErrNone ? 0 : 1;
}

std::string EnvVar(const wchar_t *name) {
    wchar_t buf[1024];
    DWORD n = GetEnvironmentVariableW(name, buf, 1024);
    if (n == 0 || n >= 1024) return std::string();
    return Narrow(std::wstring(buf, n));
}

}  // namespace

int RunDiagnose(const std::wstring &applyTarget, bool relaunch) {
    HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
    if (!out || out == INVALID_HANDLE_VALUE || GetFileType(out) == FILE_TYPE_UNKNOWN) {
        if (AttachConsole((DWORD)-1 /* ATTACH_PARENT_PROCESS */)) out = GetStdHandle(STD_OUTPUT_HANDLE);
    }
    g_out = out;
    DWORD mode = 0;
    g_console = out && out != INVALID_HANDLE_VALUE && GetConsoleMode(out, &mode);

    Env env = MakeEnv("zh-Hans");
    SetLogDir(env.dir);
    SetLogEcho(&Echo);
    std::string base = EnvVar(L"LEMONSHOT_UPDATE_BASE");
    Print("version=%s", ls_version_full());
    Print("release=%d", ls_version_is_release());
    Print("asset=%s", AssetKey());
    Print("base=%s", base.empty() ? "(正式来源)" : base.c_str());
    Print("pubkey=%s", EnvVar(L"LEMONSHOT_UPDATE_PUBKEY").empty() ? "(内置)" : "(LEMONSHOT_UPDATE_PUBKEY)");
    Print("dir=%s", Narrow(env.dir).c_str());
    Print("user-agent=%s", Narrow(UserAgent()).c_str());

    CheckResult cr = Check(env, nullptr);
    if (cr.error) return Finish(cr.error);
    const Manifest &m = cr.m;
    Print("manifest=%s source=%d", m.version.c_str(), m.source);
    if (m.verdict != LS_UPDATE_NEWER) {
        Print("result=up-to-date");
        return 2;
    }
    if (!ls_version_is_release()) {
        Print("有新版本 %s，但不能自动替换（开发构建，update.unsupported.dev）", m.version.c_str());
        Print("result=unsupported");
        return 1;
    }
    Print("asset-name=%s size=%lld sha256=%s", m.assetName.c_str(), (long long)m.size, m.sha256.c_str());
    int lastShown = -1;
    DownloadResult dr = Download(env, m, nullptr, [&](int pct) {
        if (pct / 25 != lastShown) {
            lastShown = pct / 25;
            Print("download=%d%%", pct);
        }
    });
    if (dr.error) return Finish(dr.error);
    Print("file=%s", Narrow(dr.file).c_str());

    if (!applyTarget.empty()) {
        Replaced r;
        DWORD err = 0;
        Error e = ReplaceExe(dr.file, applyTarget, r, &err);
        if (e) {
            Print("apply-error=%lu", err);
            return Finish(e);
        }
        Print("applied=%s old=%s", Narrow(r.target).c_str(), Narrow(r.old).c_str());
        if (relaunch) {
            if (!LaunchWaitPid(applyTarget, GetCurrentProcessId())) {
                RollbackReplace(r);
                return Finish(kErrInstall);
            }
            Print("relaunched=%s --wait-pid %lu", Narrow(applyTarget).c_str(), GetCurrentProcessId());
        }
    }
    return Finish(kErrNone);
}

}  // namespace update
}  // namespace ls
