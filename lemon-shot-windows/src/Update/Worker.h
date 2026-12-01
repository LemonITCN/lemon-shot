// 自动更新的后台部分（docs/update.md 3）：更新目录、update.log、取清单验签、下载安装包并核对、启动时找上次下好的更新。
// Check / Download / FindReady 会阻塞（网络、读写文件），只在后台线程或无界面的诊断模式里调用。
#pragma once

#include <windows.h>

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace ls {
namespace update {

enum Error { kErrNone = 0, kErrNetwork, kErrVerify, kErrDisk, kErrInstall };
const char *ErrorKey(Error e);   // update.error.*
const char *ErrorName(Error e);  // network / verify / disk / install（日志、诊断输出用）

// 编译时定的升级包键：ARM64 → windows-arm64，x64 → windows-x64，x86 → windows-x86
const char *AssetKey();
const wchar_t *ArchName();  // ARM64 / x64 / x86
// User-Agent：LemonShot/<版本> (Windows <系统版本>; <架构>)
std::wstring UserAgent();
// 更新目录：%LOCALAPPDATA%\LemonShot\updates；绿色版（exe 旁有 portable 文件）为 exe 旁的 data\updates；
// 设了环境变量 LEMONSHOT_UPDATE_DIR 时用它（端到端测试）
std::wstring UpdatesDir();

// ---------------------------------------------------------------- 日志

// <dir>\update.log，超过 256 KB 时清空重写；同时写进程日志。任何线程都可以调用
void SetLogDir(const std::wstring &dir);
void ULog(const char *fmt, ...);
// 诊断模式：每行另外交给 echo（写标准输出）
void SetLogEcho(void (*echo)(const char *line));

// ---------------------------------------------------------------- 清单

struct Manifest {
    std::string raw, sig;   // latest.json 原始字节与 latest.json.sig（下好后存进版本目录，启动时重新验签）
    int verdict = 0;        // ls_update_parse 的返回值（LS_UPDATE_NEWER / CURRENT / NO_ASSET）
    int source = -1;        // 从哪个来源拿到的
    std::string version, tag, assetName, sha256;
    int64_t size = 0;
    std::string notes;      // 更新说明，\n 分隔
};

struct Env {
    std::wstring dir;       // 更新目录
    std::string current;    // 当前版本 ls_version_full()
    std::string assetKey;
    std::string lang;       // zh-Hans / en
};
Env MakeEnv(const char *lang);

std::vector<std::wstring> SplitNotes(const std::string &notes);

// 按来源顺序取 latest.json + latest.json.sig 并验签，第一个通过的就用。cancel 非 0 时尽快返回
struct CheckResult {
    Error error = kErrNone;
    Manifest m;
};
CheckResult Check(const Env &env, volatile LONG *cancel);
// 重新验签解析（换语言取说明、启动时核对存下的清单）
bool Parse(const Env &env, const std::string &raw, const std::string &sig, Manifest &out);

// 下载到 <更新目录>\<版本>\<文件名>.part，60 秒没有新数据换来源；核对大小与 SHA-256 后去掉 .part，
// 再把清单与签名存进同一目录。先试拿到清单的来源，失败再按顺序试其他来源。已有核对过的同一文件时直接返回。
struct DownloadResult {
    Error error = kErrNone;
    std::wstring file;
};
DownloadResult Download(const Env &env, const Manifest &m, volatile LONG *cancel, const std::function<void(int)> &progress);

// 启动时：更新目录里比当前版本新、清单验签通过、安装包核对过的那个（没有返回 false）；
// 顺带删掉不比当前新的、核对不过的版本目录
bool FindReady(const Env &env, Manifest &m, std::wstring &file);

// 核对文件大小与 SHA-256（整个文件读进内存）
bool VerifyFile(const std::wstring &path, int64_t size, const std::string &sha256Hex);

}  // namespace update
}  // namespace ls
