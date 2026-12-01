// 自动更新的替换部分（docs/update.md 6 Windows）：
// 运行中的 exe 改名为 .old → 复制新 exe 到原位置 → 失败就把 .old 改回；exe 名字和位置不变（开机启动、快捷方式继续有效）。
// 目录不可写时以管理员身份启动下载好的新 exe（--apply-update）由它替换。
#pragma once

#include <windows.h>

#include <string>

#include "Update/Worker.h"

namespace ls {
namespace update {

struct Replaced {
    std::wstring target;  // 被替换的 exe
    std::wstring old;     // 原来的 exe 改名后的位置
};

// 用 newExe 替换 target。失败时已经回滚，*win32 为第一步失败的系统错误码（改名就被拒 = ERROR_ACCESS_DENIED）
Error ReplaceExe(const std::wstring &newExe, const std::wstring &target, Replaced &out, DWORD *win32);
// 替换之后又失败了（新 exe 起不来）：删掉新 exe，把 .old 改回
bool RollbackReplace(const Replaced &r);
// 目录能不能建文件（Program Files 等对普通用户不可写）
bool DirWritable(const std::wstring &dir);
// 启动 target --wait-pid <pid>（普通权限，不继承句柄）
bool LaunchWaitPid(const std::wstring &target, DWORD pid);
// 以管理员身份启动 newExe --apply-update "<target>" <pid>。失败时 *cancelled 表示用户在 UAC 里点了「否」
bool LaunchElevatedApply(HWND owner, const std::wstring &newExe, const std::wstring &target, DWORD pid, bool *cancelled);
// 每次启动在后台删掉 exe 旁的 .old（删不掉就下次再删）
void CleanupOldExeAsync();
// 以管理员身份替换失败时 --apply-update 在更新目录留下 apply-failed 标记；启动时取走（有则返回 true 并删掉）
bool TakeApplyFailure(const std::wstring &updatesDir);

}  // namespace update
}  // namespace ls
