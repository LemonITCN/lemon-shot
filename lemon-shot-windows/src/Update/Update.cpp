// 自动更新的界面线程部分：状态机、定时检查、提示卡片的显示时机、「更新并重启」。
// 后台线程只做网络与文件（Worker.cpp），结果用 tool::PostToUi 送回界面线程，状态只在界面线程改。
#include "Update/Update.h"

#include <memory>

#include "App/App.h"
#include "Audio/Audio.h"
#include "Capture/Capture.h"
#include "LongShot/LongShot.h"
#include "OCR/ToolUI.h"
#include "Prefs/Prefs.h"
#include "Record/Record.h"
#include "Settings/I18n.h"
#include "Settings/Settings.h"
#include "Shell/Shell.h"
#include "UI/Toast.h"
#include "UI/Window.h"
#include "Update/Card.h"
#include "Update/Install.h"
#include "Update/Worker.h"
#include "Util/Util.h"
#include "lemonshot_extras.h"

namespace ls {
namespace update {

namespace {

enum { TIMER_FIRST = 1, TIMER_PERIODIC = 2, TIMER_CARD = 3 };
const UINT kFirstDelayMs = 30 * 1000;         // 启动 30 秒后检查一次
const UINT kPeriodMs = 6 * 60 * 60 * 1000;    // 之后每 6 小时
const UINT kCardPollMs = 500;                 // 卡片：截图层、录屏期间收起，结束后再显示
const double kCaptureSuppressSec = 1.0;

Status g_status;
bool g_started = false, g_shutdown = false, g_autoOn = false;

// 后台任务：同一时间只有一个
volatile LONG g_cancel = 0;
bool g_jobRunning = false, g_jobManual = false, g_pendingManual = false;
int g_jobId = 0;      // 当前有效的任务号：「更新并重启」时加 1，让正在跑的任务结果作废
int g_runningId = 0;  // 正在跑的那个任务的任务号

// 已下载并校验好的新版本
Manifest g_readyManifest;
std::wstring g_readyFile;
// 本机构建发现的新版本（只提示）
Manifest g_availManifest;

// 卡片
bool g_cardWanted = false;
card::View g_cardView;
std::string g_dismissed;  // 「稍后」过的版本：本次运行不再弹
double g_suppressUntil = 0;

const wchar_t kHomeZh[] = L"https://product.lemonit.cn/lemon-shot/";
const wchar_t kHomeEn[] = L"https://product.lemonit.cn/lemon-shot/en/";
const wchar_t kChangelogZh[] = L"https://product.lemonit.cn/lemon-shot/changelog/";
const wchar_t kChangelogEn[] = L"https://product.lemonit.cn/lemon-shot/en/changelog/";

class Pump : public Window {
protected:
    LRESULT Handle(UINT msg, WPARAM wp, LPARAM lp) override;
};
Pump *g_pump = nullptr;

void Changed(bool structural) {
    prefs::OnUpdateStatusChanged(structural);
}

void SetState(State s) {
    g_status.state = s;
    Changed(true);
}

bool Release() { return ls_version_is_release() != 0; }

bool Newer(const std::string &a, const std::string &b) { return ls_version_compare(a.c_str(), b.c_str()) > 0; }

// 正在截图、录屏（含倒计时）、长截图、带壳截图延时中：卡片不显示
bool CardBlocked() { return capture::IsActive() || record::IsRecording() || longshot::IsActive() || shell::IsPending(); }

// 正在截图、录屏、录音、长截图：不更新
bool BusyForApply() { return capture::IsActive() || record::IsRecording() || audio::IsRecording() || longshot::IsActive(); }

void SyncCard() {
    if (!g_cardWanted || g_shutdown) {
        card::Hide();
        if (g_pump && g_pump->Hwnd()) KillTimer(g_pump->Hwnd(), TIMER_CARD);
        return;
    }
    if (CardBlocked() || NowSeconds() < g_suppressUntil)
        card::Hide();
    else if (!card::Visible())
        card::Show(g_cardView);
}

void ShowCard(bool ready, bool force) {
    const Manifest &m = ready ? g_readyManifest : g_availManifest;
    if (!force && m.version == g_dismissed) return;
    g_cardView = card::View();
    g_cardView.ready = ready;
    g_cardView.version = Widen(m.version);
    g_cardView.notes = SplitNotes(m.notes);
    g_cardWanted = true;
    card::Hide();  // 内容可能换了：下面重新显示
    SyncCard();
    if (g_pump && g_pump->Hwnd()) SetTimer(g_pump->Hwnd(), TIMER_CARD, kCardPollMs, nullptr);
}

void DropCard() {
    g_cardWanted = false;
    SyncCard();
}

void ToastError(const char *errorKey) {
    toast::Show(i18n::T("update.status.error", {{"reason", T(errorKey)}}), "triangle-alert");
}

void StartCheck(bool manual);

// 任务结束（不论结果）：过期的任务（「更新并重启」时取消了的）丢掉结果
bool FinishJob(int id, bool &manual) {
    g_jobRunning = false;
    manual = g_jobManual;
    g_jobManual = false;
    if (id != g_jobId || g_shutdown) {
        if (g_pendingManual && !g_shutdown && g_status.state != State::Applying) {
            g_pendingManual = false;
            StartCheck(true);
        }
        return false;
    }
    return true;
}

void OnChecked(int id, const CheckResult &cr) {
    bool manual;
    if (!FinishJob(id, manual)) return;
    if (cr.error) {
        if (g_status.hasReady) {
            g_status.state = State::Ready;
            g_status.version = g_status.readyVersion;
        } else {
            g_status.state = State::Error;
            g_status.errorKey = ErrorKey(cr.error);
        }
        Changed(true);
        if (manual) ToastError(ErrorKey(cr.error));
        return;
    }
    const Manifest &m = cr.m;
    bool newer = Newer(m.version, ls_version_full());
    if (!Release() && newer) {
        // 本机构建：只提示「发现新版本」+「去官网下载」
        g_availManifest = m;
        g_status.state = State::Available;
        g_status.version = m.version;
        g_status.reasonKey = "update.unsupported.dev";
        Changed(true);
        ShowCard(false, manual);
        return;
    }
    if (g_status.hasReady) {
        // 已有下好的（没找到比它更新的）
        g_status.state = State::Ready;
        g_status.version = g_status.readyVersion;
        Changed(true);
        if (manual) ShowCard(true, true);
        return;
    }
    if (newer) ULog("检查：%s 比当前新但清单里没有 %s 的安装包", m.version.c_str(), AssetKey());
    g_status.state = State::UpToDate;
    Changed(true);
    if (manual) toast::Show(T("update.status.upToDate"), "circle-check");
}

void OnDownloadStarted(int id, const std::string &version) {
    if (id != g_jobId || g_shutdown) return;
    g_status.state = State::Downloading;
    g_status.version = version;
    g_status.percent = 0;
    Changed(true);
}

void OnProgress(int id, int percent) {
    if (id != g_jobId || g_shutdown || g_status.state != State::Downloading) return;
    if (percent == g_status.percent) return;
    g_status.percent = percent;
    Changed(false);
}

void OnDownloaded(int id, const Manifest &m, const DownloadResult &dr) {
    bool manual;
    if (!FinishJob(id, manual)) return;
    if (dr.error) {
        ULog("下载 %s 失败：%s", m.version.c_str(), ErrorName(dr.error));
        if (g_status.hasReady) {
            g_status.state = State::Ready;
            g_status.version = g_status.readyVersion;
        } else {
            g_status.state = State::Error;
            g_status.errorKey = ErrorKey(dr.error);
        }
        Changed(true);
        if (manual) ToastError(ErrorKey(dr.error));
        return;
    }
    g_readyManifest = m;
    g_readyFile = dr.file;
    g_status.hasReady = true;
    g_status.readyVersion = m.version;
    g_status.state = State::Ready;
    g_status.version = m.version;
    Changed(true);
    ShowCard(true, manual);
}

void OnFoundReady(const Manifest &m, const std::wstring &file) {
    if (g_shutdown || g_status.hasReady) return;
    g_readyManifest = m;
    g_readyFile = file;
    g_status.hasReady = true;
    g_status.readyVersion = m.version;
    if (!g_jobRunning) {
        g_status.state = State::Ready;
        g_status.version = m.version;
    }
    Changed(true);
    ShowCard(true, false);
}

void StartCheck(bool manual) {
    if (g_shutdown || g_status.state == State::Applying) return;
    if (g_jobRunning) {
        // 正在检查/下载：结果出来时按手动检查告诉用户；正在跑的是已作废的任务就等它结束再检查
        if (manual) {
            if (g_runningId == g_jobId)
                g_jobManual = true;
            else
                g_pendingManual = true;
        }
        return;
    }
    int id = ++g_jobId;
    g_runningId = id;
    g_jobRunning = true;
    g_jobManual = manual;
    g_pendingManual = false;
    InterlockedExchange(&g_cancel, 0);
    // 已有下好的更新时，自动检查不打扰（状态保持「已准备好」）
    if (!(g_status.hasReady && !manual)) SetState(State::Checking);
    Env env = MakeEnv(i18n::Lang());
    std::string readyVersion = g_status.hasReady ? g_status.readyVersion : std::string();
    bool release = Release();
    bool ok = tool::RunDetached([id, env, readyVersion, release]() {
        CheckResult cr = Check(env, &g_cancel);
        bool download = release && !cr.error && cr.m.verdict == LS_UPDATE_NEWER &&
                        (readyVersion.empty() || Newer(cr.m.version, readyVersion));
        if (!download || g_cancel) {
            tool::PostToUi([id, cr]() { OnChecked(id, cr); });
            return;
        }
        std::string version = cr.m.version;
        tool::PostToUi([id, version]() { OnDownloadStarted(id, version); });
        DownloadResult dr = Download(env, cr.m, &g_cancel, [id](int pct) { tool::PostToUi([id, pct]() { OnProgress(id, pct); }); });
        Manifest m = cr.m;
        tool::PostToUi([id, m, dr]() { OnDownloaded(id, m, dr); });
    });
    if (!ok) {
        CheckResult cr;
        cr.error = kErrNetwork;
        OnChecked(id, cr);
    }
}

void Schedule() {
    if (!g_pump || !g_pump->Hwnd()) return;
    KillTimer(g_pump->Hwnd(), TIMER_FIRST);
    KillTimer(g_pump->Hwnd(), TIMER_PERIODIC);
    g_autoOn = settings::Bool("update.auto");
    if (g_autoOn) SetTimer(g_pump->Hwnd(), TIMER_FIRST, kFirstDelayMs, nullptr);
}

LRESULT Pump::Handle(UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_TIMER) {
        switch (wp) {
        case TIMER_FIRST:
            KillTimer(hwnd_, TIMER_FIRST);
            SetTimer(hwnd_, TIMER_PERIODIC, kPeriodMs, nullptr);
            StartCheck(false);
            return 0;
        case TIMER_PERIODIC: StartCheck(false); return 0;
        case TIMER_CARD: SyncCard(); return 0;
        }
    }
    return Window::Handle(msg, wp, lp);
}

// 替换没成功：关于页显示 update.status.error + 原因，toast 用 update.installFailed；下好的更新保留，可以再点「更新并重启」
void Fail(Error e) {
    g_status.state = State::Error;
    g_status.errorKey = ErrorKey(e);
    Changed(true);
    toast::Show(T("update.installFailed"), "triangle-alert");
}

// 换语言：重新验签解析，取对应语言的更新说明
void Reparse(Manifest &m) {
    if (m.raw.empty()) return;
    Manifest fresh;
    if (Parse(MakeEnv(i18n::Lang()), m.raw, m.sig, fresh)) m.notes = fresh.notes;
}

}  // namespace

const Status &Current() { return g_status; }

std::wstring StatusText(const Status &s, std::wstring *second) {
    if (second) second->clear();
    std::wstring v = Widen(s.version);
    switch (s.state) {
    case State::Checking: return T("update.status.checking");
    case State::UpToDate: return T("update.status.upToDate");
    case State::Available:
        if (second && s.reasonKey && *s.reasonKey) *second = T(s.reasonKey);
        return i18n::T("update.status.available", {{"version", v}});
    case State::Downloading: return i18n::T("update.status.downloading", {{"version", v}, {"percent", FormatW(L"%d", s.percent)}});
    case State::Ready: return i18n::T("update.status.ready", {{"version", v}});
    case State::Applying: return T("update.status.applying");
    case State::Error: return i18n::T("update.status.error", {{"reason", T(s.errorKey && *s.errorKey ? s.errorKey : "update.error.network")}});
    default: return std::wstring();
    }
}

void Start() {
    if (g_started) return;
    g_started = true;
    tool::InitDispatcher();
    Env env = MakeEnv(i18n::Lang());
    SetLogDir(env.dir);
    ULog("启动：LemonShot %s（%s，%s）", ls_version_full(), Release() ? "正式构建" : "本机构建", AssetKey());
    CleanupOldExeAsync();

    // 刚更新过：lastRunVersion 比自己旧
    std::string current = ls_version_full();
    Json &state = settings::State();
    const Json *last = state.Find("lastRunVersion");
    std::string lastV = last && last->IsString() ? last->AsString() : std::string();
    if (!lastV.empty() && ls_version_compare(lastV.c_str(), current.c_str()) < 0) {
        ULog("启动：已从 %s 更新到 %s", lastV.c_str(), current.c_str());
        toast::Show(i18n::T("update.updated", {{"version", Widen(current)}}), "circle-check");
    }
    if (lastV != current) {
        state.Set("lastRunVersion", Json::MakeString(current));
        settings::SaveState();
    }

    // 上次以管理员身份替换失败（--apply-update 留下的标记）：告诉用户
    if (TakeApplyFailure(env.dir)) toast::Show(T("update.installFailed"), "triangle-alert");

    g_pump = new Pump();
    if (!g_pump->CreateWin(0, 0, 0, 0, 0, 0, HWND_MESSAGE, L"LemonShot.Update")) ULog("启动：消息窗口创建失败（%lu）", GetLastError());
    // 上次下好没装的（只有正式构建会下载）
    if (Release()) {
        tool::RunDetached([env]() {
            Manifest m;
            std::wstring file;
            if (FindReady(env, m, file)) tool::PostToUi([m, file]() { OnFoundReady(m, file); });
        });
    }
    Schedule();
}

void Shutdown() {
    g_shutdown = true;
    InterlockedExchange(&g_cancel, 1);
    if (g_pump && g_pump->Hwnd()) {
        KillTimer(g_pump->Hwnd(), TIMER_FIRST);
        KillTimer(g_pump->Hwnd(), TIMER_PERIODIC);
        KillTimer(g_pump->Hwnd(), TIMER_CARD);
    }
    g_cardWanted = false;
    card::Hide();
}

void CheckNow() {
    if (!g_started) return;
    StartCheck(true);
}

void RestartToUpdate() {
    if (!g_started || g_shutdown || !g_status.hasReady || g_status.state == State::Applying) return;
    if (BusyForApply()) {
        toast::Show(T("update.busy"), "triangle-alert");
        return;
    }
    // 文件被清理软件删掉了：回到没有更新的状态，下次检查重新下载
    WIN32_FILE_ATTRIBUTE_DATA fad;
    if (!GetFileAttributesExW(g_readyFile.c_str(), GetFileExInfoStandard, &fad) ||
        (((int64_t)fad.nFileSizeHigh << 32) | fad.nFileSizeLow) != g_readyManifest.size) {
        ULog("更新并重启：%s 不在了", Narrow(g_readyFile).c_str());
        g_status.hasReady = false;
        g_status.readyVersion.clear();
        DropCard();
        Fail(kErrVerify);
        return;
    }
    // 停掉正在跑的检查/下载（结果作废）
    ++g_jobId;
    InterlockedExchange(&g_cancel, 1);
    DropCard();
    SetState(State::Applying);
    ULog("更新并重启：%s → %s", ls_version_full(), g_readyManifest.version.c_str());

    std::wstring target = ExePath();
    DWORD pid = GetCurrentProcessId();
    bool elevate = !DirWritable(PathDir(target));
    if (!elevate) {
        Replaced r;
        DWORD err = 0;
        Error e = ReplaceExe(g_readyFile, target, r, &err);
        if (e == kErrNone) {
            if (!LaunchWaitPid(target, pid)) {
                RollbackReplace(r);
                Fail(kErrInstall);
                return;
            }
            app::Quit();  // 和「退出 LemonShot」同一条路径：保存设置、状态，收起窗口
            return;
        }
        if (err != ERROR_ACCESS_DENIED) {
            Fail(e);
            return;
        }
        elevate = true;  // 改名被拒：同样请管理员来替换
    }
    bool cancelled = false;
    if (!LaunchElevatedApply(app::MainHwnd(), g_readyFile, target, pid, &cancelled)) {
        Fail(kErrInstall);  // 用户在 UAC 里点了「否」也算替换失败；下好的更新还在，可以再点
        return;
    }
    app::Quit();
}

void OnSettingsChanged() {
    if (!g_started || g_shutdown) return;
    if (settings::Bool("update.auto") != g_autoOn) Schedule();
}

void OnAppearanceChanged() {
    if (card::Visible()) card::Rerender();
}

void OnLanguageChanged() {
    if (!g_started) return;
    Reparse(g_readyManifest);
    Reparse(g_availManifest);
    if (g_cardWanted) {
        const Manifest &m = g_cardView.ready ? g_readyManifest : g_availManifest;
        g_cardView.notes = SplitNotes(m.notes);
        if (card::Visible()) card::Show(g_cardView);
    }
}

void HideCardForCapture() {
    if (!g_cardWanted) return;
    g_suppressUntil = NowSeconds() + kCaptureSuppressSec;
    card::Hide();
}

void SetStatusForSelfTest(State s) { g_status.state = s; }

namespace card {

void OnLater() {
    g_dismissed = Narrow(g_cardView.version);
    DropCard();
}

void OnPrimary(bool ready) {
    if (ready) {
        RestartToUpdate();
        return;
    }
    ShellOpen(i18n::IsChinese() ? kHomeZh : kHomeEn);
}

void OnWhatsNew() { ShellOpen(i18n::IsChinese() ? kChangelogZh : kChangelogEn); }

}  // namespace card

}  // namespace update
}  // namespace ls
