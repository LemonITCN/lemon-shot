// HTTP 请求（spec 5 Windows 部分）：WinHTTP 同步调用，只在后台线程使用。超时 15 秒。
// Win7/8 的 WinHTTP 默认不开 TLS 1.1/1.2，用 WINHTTP_OPTION_SECURE_PROTOCOLS 显式开启；
// 代理：Win8.1+ 用 WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY（跟随系统设置）；更早的系统用 DEFAULT_PROXY，再按 IE 代理设置逐个请求补上。
#pragma once

#include <windows.h>

#include <cstdint>
#include <functional>
#include <string>

namespace ls {
namespace http {

struct Response {
    int status = 0;       // 没有拿到响应时为 0
    std::string body;
    std::wstring error;   // 网络错误说明（系统文案），status 为 0 时有值
};

// headers 每行一个 "Name: value"，用 \n 分隔
Response Send(const std::string &method, const std::string &url, const std::string &headers, const std::string &body);

// ---------------------------------------------------------------- 流式 GET（自动更新用，docs/update.md 3）

struct GetOptions {
    // User-Agent：流式 GET 用自己的会话，第一次调用时的值在进程内一直有效
    std::wstring userAgent;
    std::string headers;               // 同 Send
    DWORD connectTimeoutMs = 15000;    // 解析域名、建连接、发请求
    DWORD receiveTimeoutMs = 15000;    // 等响应头、两块数据之间最多等多久（下载安装包用 60 秒：没有新数据算卡住）
    // 拿到最终响应（已跟随跳转）后调用一次：状态码、Content-Length（没有为 -1）；返回 false 中止
    std::function<bool(int status, int64_t length)> onResponse;
    // 每收到一块数据调用一次；返回 false 中止
    std::function<bool(const char *data, size_t size)> onData;
};

struct GetResult {
    int status = 0;          // 没有拿到响应时为 0
    bool aborted = false;    // 回调要求中止
    bool complete = false;   // 正文完整收完（状态码另看）
    DWORD error = 0;         // WinHTTP 错误码，成功为 0
    std::wstring errorText;  // 系统文案
};

GetResult Get(const std::string &url, const GetOptions &opt);

}  // namespace http
}  // namespace ls
