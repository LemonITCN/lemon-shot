// 自动更新提示卡片（docs/update.md 5.1）：主屏工作区右上角，距屏幕边 16pt，宽 340pt，高随内容；
// popoverBg 底、圆角 popover.radius、1pt border 边，自己画阴影（同工具栏阴影参数）。
// 不抢焦点、置顶、不进截图/录屏画面（Win10 2004+）。截图层、录屏期间由 Update.cpp 收起，结束后再显示。
#pragma once

#include <string>
#include <vector>

#include "UI/Gfx.h"

namespace ls {
namespace update {
namespace card {

enum { BTN_NONE = 0, BTN_NOTES, BTN_LATER, BTN_PRIMARY };

struct View {
    bool ready = true;                // false = available（不能自动替换：主按钮换成「去官网下载」）
    std::wstring version;
    std::vector<std::wstring> notes;  // 更新说明（最多显示 3 行）
    int hover = BTN_NONE, pressed = BTN_NONE;
};

// 逻辑尺寸（不含阴影边距）
SizeF Size(const View &v);
// 屏幕与自测共用
void Draw(Canvas &c, RectF r, const View &v);
// 外围留给阴影的边距（逻辑点）
float Margin();

// 屏幕窗口
void Show(const View &v);  // 显示或换内容（位置按当前主屏重新算）
void Hide();
bool Visible();
void Rerender();           // 主题变化后重画

// 按钮动作：在 Update.cpp 实现
void OnLater();
void OnPrimary(bool ready);
void OnWhatsNew();

}  // namespace card
}  // namespace update
}  // namespace ls
