#include "Update/Install.h"

#include <shellapi.h>

#include <cwctype>
#include <vector>

#include "OCR/ToolUI.h"
#include "Update/Update.h"
#include "Util/Util.h"

namespace ls {
namespace update {

namespace {

int64_t FileSize(const std::wstring &path) {
    WIN32_FILE_ATTRIBUTE_DATA fad;
    if (!GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &fad)) return -1;
    return ((int64_t)fad.nFileSizeHigh << 32) | fad.nFileSizeLow;
}

bool EndsWithExe(const std::wstring &p) {
    if (p.size() < 5) return false;
    std::wstring tail = p.substr(p.size() - 4);
    for (auto &c : tail) c = (wchar_t)std::towlower(c);
    return tail == L".exe";
}

bool IsAbsolute(const std::wstring &p) {
    return (p.size() > 2 && p[1] == L':' && (p[2] == L'\\' || p[2] == L'/')) || (p.size() > 2 && p[0] == L'\\' && p[1] == L'\\');
}

// exe 旁的 .old：<exe>.old 与换名用的 <exe>.<数字>.old
std::vector<std::wstring> OldFiles(const std::wstring &exe) {
    std::vector<std::wstring> v;
    std::wstring dir = PathDir(exe);
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW((exe + L".*old").c_str(), &fd);
    if (h == INVALID_HANDLE_VALUE) return v;
    do {
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
        std::wstring n = fd.cFileName;
        if (n.size() > 4 && n.compare(n.size() - 4, 4, L".old") == 0) v.push_back(PathJoin(dir, n));
    } while (FindNextFileW(h, &fd));
    FindClose(h);
    return v;
}

// 用普通权限打开：管理员进程直接启动的子进程也是管理员，交给 explorer.exe 由当前登录的桌面去启动
bool LaunchViaExplorer(const std::wstring &target) {
    wchar_t win[MAX_PATH] = {};
    UINT n = GetWindowsDirectoryW(win, MAX_PATH);
    std::wstring explorer = (n && n < MAX_PATH) ? PathJoin(std::wstring(win, n), L"explorer.exe") : L"explorer.exe";
    std::wstring cmd = L"explorer.exe \"" + target + L"\"";
    STARTUPINFOW si = {};
    si.cb = sizeof si;
    PROCESS_INFORMATION pi = {};
    if (!CreateProcessW(explorer.c_str(), &cmd[0], nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) {
        ULog("apply-update：explorer.exe 启动失败（%lu）", GetLastError());
        return false;
    }
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return true;
}

}  // namespace

bool DirWritable(const std::wstring &dir) {
    std::wstring probe = PathJoin(dir, FormatW(L".lemonshot-write-test-%lu.tmp", GetCurrentProcessId()));
    HANDLE h = CreateFileW(probe.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE,
                           nullptr);
    if (h == INVALID_HANDLE_VALUE) {
        DWORD err = GetLastError();
        if (err == ERROR_FILE_EXISTS) return true;  // 同名探测文件还在（上次没删掉）：能建过文件就算可写
        ULog("替换：目录不可写 %s（%lu）", Narrow(dir).c_str(), err);
        return false;
    }
    CloseHandle(h);
    return true;
}

Error ReplaceExe(const std::wstring &newExe, const std::wstring &target, Replaced &out, DWORD *win32) {
    if (win32) *win32 = 0;
    out.target = target;
    int64_t want = FileSize(newExe);
    if (want <= 0) {
        if (win32) *win32 = GetLastError();
        ULog("替换：新 exe 不在了 %s", Narrow(newExe).c_str());
        return kErrInstall;
    }
    // 上次留下的 .old 先删；删不掉（比如还被占着）就换个名字
    out.old = target + L".old";
    if (GetFileAttributesW(out.old.c_str()) != INVALID_FILE_ATTRIBUTES && !DeleteFileW(out.old.c_str())) {
        SetFileAttributesW(out.old.c_str(), FILE_ATTRIBUTE_NORMAL);
        if (!DeleteFileW(out.old.c_str())) out.old = target + FormatW(L".%lu.old", GetTickCount());
    }
    // 1. 运行中的 exe 可以改名
    if (!MoveFileExW(target.c_str(), out.old.c_str(), MOVEFILE_REPLACE_EXISTING)) {
        DWORD err = GetLastError();
        if (win32) *win32 = err;
        ULog("替换：%s 改名为 .old 失败（%lu）", Narrow(target).c_str(), err);
        return kErrInstall;
    }
    // 2. 复制新 exe 到原位置并核对大小
    bool copied = CopyFileW(newExe.c_str(), target.c_str(), FALSE) != FALSE;
    DWORD err = copied ? 0 : GetLastError();
    if (copied && FileSize(target) != want) {
        copied = false;
        err = ERROR_WRITE_FAULT;
    }
    if (copied) {
        ULog("替换：%s 已换成新版本（旧的在 %s）", Narrow(target).c_str(), Narrow(PathName(out.old)).c_str());
        return kErrNone;
    }
    if (win32) *win32 = err;
    ULog("替换：复制新 exe 失败（%lu），回滚", err);
    // 3. 失败：把 .old 改回
    RollbackReplace(out);
    return err == ERROR_DISK_FULL || err == ERROR_HANDLE_DISK_FULL ? kErrDisk : kErrInstall;
}

bool RollbackReplace(const Replaced &r) {
    if (GetFileAttributesW(r.target.c_str()) != INVALID_FILE_ATTRIBUTES) {
        SetFileAttributesW(r.target.c_str(), FILE_ATTRIBUTE_NORMAL);
        DeleteFileW(r.target.c_str());
    }
    if (MoveFileExW(r.old.c_str(), r.target.c_str(), MOVEFILE_REPLACE_EXISTING)) {
        ULog("回滚：已把 %s 改回", Narrow(PathName(r.target)).c_str());
        return true;
    }
    DWORD err = GetLastError();
    // 改不回来（极少见）：至少复制一份回去，免得原位置没有 exe
    if (CopyFileW(r.old.c_str(), r.target.c_str(), FALSE)) {
        ULog("回滚：改名失败（%lu），已复制回原位置", err);
        return true;
    }
    ULog("回滚失败（%lu / %lu）：旧版本在 %s", err, GetLastError(), Narrow(r.old).c_str());
    return false;
}

bool LaunchWaitPid(const std::wstring &target, DWORD pid) {
    std::wstring cmd = L"\"" + target + L"\" --wait-pid " + FormatW(L"%lu", pid);
    STARTUPINFOW si = {};
    si.cb = sizeof si;
    PROCESS_INFORMATION pi = {};
    std::wstring dir = PathDir(target);
    if (!CreateProcessW(target.c_str(), &cmd[0], nullptr, nullptr, FALSE, 0, nullptr, dir.empty() ? nullptr : dir.c_str(), &si, &pi)) {
        ULog("替换：启动新版本失败（%lu）", GetLastError());
        return false;
    }
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    ULog("替换：已启动新版本，等进程 %lu 退出", pid);
    return true;
}

bool LaunchElevatedApply(HWND owner, const std::wstring &newExe, const std::wstring &target, DWORD pid, bool *cancelled) {
    if (cancelled) *cancelled = false;
    std::wstring params = L"--apply-update \"" + target + L"\" " + FormatW(L"%lu", pid);
    SHELLEXECUTEINFOW sei = {};
    sei.cbSize = sizeof sei;
    sei.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI;
    sei.hwnd = owner;
    sei.lpVerb = L"runas";
    sei.lpFile = newExe.c_str();
    sei.lpParameters = params.c_str();
    std::wstring dir = PathDir(newExe);
    sei.lpDirectory = dir.c_str();
    sei.nShow = SW_HIDE;
    ULog("替换：目录不可写，请求管理员权限运行 %s", Narrow(PathName(newExe)).c_str());
    if (!ShellExecuteExW(&sei)) {
        DWORD err = GetLastError();
        if (cancelled) *cancelled = err == ERROR_CANCELLED;
        ULog("替换：管理员权限%s（%lu）", err == ERROR_CANCELLED ? "被用户拒绝" : "启动失败", err);
        return false;
    }
    if (sei.hProcess) CloseHandle(sei.hProcess);
    return true;
}

void CleanupOldExeAsync() {
    std::wstring exe = ExePath();
    if (exe.empty()) return;
    tool::RunDetached([exe]() {
        // 旧进程刚退出时映像可能还没释放：隔 2 秒再试，最多 5 次
        for (int attempt = 0; attempt < 5; ++attempt) {
            std::vector<std::wstring> left;
            for (const std::wstring &f : OldFiles(exe)) {
                SetFileAttributesW(f.c_str(), FILE_ATTRIBUTE_NORMAL);
                if (!DeleteFileW(f.c_str())) left.push_back(f);
            }
            if (left.empty()) return;
            Sleep(2000);
        }
    });
}

void WaitForProcessExit(DWORD pid, DWORD ms) {
    if (!pid || pid == GetCurrentProcessId()) return;
    HANDLE h = OpenProcess(SYNCHRONIZE, FALSE, pid);
    if (!h) return;  // 已经退出（或 PID 无效）
    DWORD r = WaitForSingleObject(h, ms);
    CloseHandle(h);
    if (r == WAIT_TIMEOUT) ULog("启动：等进程 %lu 退出超时（%lu ms），继续启动", pid, ms);
}

bool TakeApplyFailure(const std::wstring &updatesDir) {
    std::wstring marker = PathJoin(updatesDir, L"apply-failed");
    if (GetFileAttributesW(marker.c_str()) == INVALID_FILE_ATTRIBUTES) return false;
    DeleteFileW(marker.c_str());
    ULog("启动：上次以管理员身份替换没成功");
    return true;
}

int RunApplyUpdate(const std::wstring &target, DWORD pid) {
    std::wstring self = ExePath();
    // 自己在 <更新目录>\<版本>\ 里：日志写到更新目录（管理员可能是另一个账号，不用它的 %LOCALAPPDATA%）
    std::wstring updatesDir = PathDir(PathDir(self));
    SetLogDir(updatesDir);
    ULog("apply-update（管理员）：目标 %s，等进程 %lu 退出", Narrow(target).c_str(), pid);
    if (!IsAbsolute(target) || !EndsWithExe(target) || lstrcmpiW(target.c_str(), self.c_str()) == 0) {
        ULog("apply-update：目标路径不对，不替换");
        return 2;
    }
    WaitForProcessExit(pid, 20000);
    Replaced r;
    DWORD err = 0;
    Error e = ReplaceExe(self, target, r, &err);
    if (e == kErrNone) {
        // 旧进程已经退出：.old 现在就能删（普通用户没有这个目录的写权限，以后删不掉）
        if (!DeleteFileW(r.old.c_str())) ULog("apply-update：%s 暂时删不掉（%lu）", Narrow(r.old).c_str(), GetLastError());
    } else {
        // 重新打开的是旧版本：留个标记，它启动时 toast update.installFailed
        const char reason[] = "install";
        WriteFileAtomic(PathJoin(updatesDir, L"apply-failed"), reason, sizeof reason - 1);
    }
    // 不论成败都把（新或回滚后的旧）程序以普通权限打开，免得用户手里没有在运行的 LemonShot
    LaunchViaExplorer(target);
    ULog("apply-update：%s", e == kErrNone ? "完成" : ErrorName(e));
    return e == kErrNone ? 0 : 1;
}

}  // namespace update
}  // namespace ls
