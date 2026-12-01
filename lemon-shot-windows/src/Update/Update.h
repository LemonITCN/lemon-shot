// 自动更新（docs/update.md）：后台检查、下载、校验，右上角提示卡片，「更新并重启」替换 exe。
// 验签、版本比较、清单解析、下载地址都在内核（lemonshot_extras.h「自动更新」一节），这里只负责网络、文件、替换与界面。
// 除 RunApplyUpdate / RunDiagnose / WaitForProcessExit 外，函数都在界面线程调用。
#pragma once

#include <windows.h>

#include <string>
#include <vector>

namespace ls {
namespace update {

enum class State { Idle, Checking, UpToDate, Available, Downloading, Ready, Applying, Error };

struct Status {
    State state = State::Idle;
    std::string version;        // available / downloading / ready：新版本号
    int percent = 0;            // downloading
    const char *errorKey = "";  // error：update.error.*
    const char *reasonKey = ""; // available：为什么不能自动更新（update.unsupported.*）
    bool hasReady = false;      // 已下载并校验好一个新版本（菜单「更新并重启」、关于页按钮）
    std::string readyVersion;
};

const Status &Current();

// 状态文字（关于页）：idle 为空；second 为 available 时下一行的灰字说明
std::wstring StatusText(const Status &s, std::wstring *second = nullptr);

// 启动（主窗口建好之后）：后台删 exe 旁的 .old、刚更新过 toast、找上次下好的更新、安排定时检查
void Start();
// 退出前：停掉后台下载与定时器，收起卡片
void Shutdown();
// 菜单「检查更新…」/ 关于页按钮：结果用 toast 告诉用户
void CheckNow();
// 菜单「更新并重启」/ 卡片 / 关于页按钮
void RestartToUpdate();
// update.auto 等设置变化
void OnSettingsChanged();
// 主题、语言变化：卡片重画（语言变了换更新说明的语言）
void OnAppearanceChanged();
void OnLanguageChanged();
// 截图前调用（与 toast::HideNow 同处）：卡片立即收起，截图层、录屏结束后再出来
void HideCardForCapture();

// 自测：把状态设成给定值（关于页显示用）
void SetStatusForSelfTest(State s);

// ---------------------------------------------------------------- 命令行（见 main.cpp）

// --wait-pid：等那个进程退出（最多 ms 毫秒）再继续启动
void WaitForProcessExit(DWORD pid, DWORD ms);
// --apply-update "<目标 exe>" <PID>：以管理员身份运行的新 exe 替换目标后用普通权限重新打开，然后退出
int RunApplyUpdate(const std::wstring &target, DWORD pid);
// --diagnose-update [--apply <exe>] [--no-relaunch]：无界面走一遍检查 → 下载 → 校验 →（可选）替换，结果写到标准输出
int RunDiagnose(const std::wstring &applyTarget, bool relaunch);

}  // namespace update
}  // namespace ls
