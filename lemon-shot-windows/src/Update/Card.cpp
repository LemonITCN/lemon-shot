#include "Update/Card.h"

#include <windows.h>

#include <cmath>

#include "Prefs/Widgets.h"
#include "Settings/I18n.h"
#include "UI/Controls.h"
#include "UI/Window.h"
#include "Util/Api.h"
#include "Util/Util.h"

namespace ls {
namespace update {
namespace card {

namespace {

const float kWidth = 340, kPad = 16, kIcon = 40, kIconGap = 12, kTitleH = 22, kNoteGap = 4, kNoteH = 17, kButtonsGap = 14,
            kButtonGap = 8, kLinkPadX = 6, kScreenGap = 16;
const float kMargin = 20;  // 阴影边距（toolbar.shadowBlur 16 + 偏移 4）
const int kMaxNotes = 3;

const Tokens &K() { return theme::Tok(); }
const UiColors &U() { return theme::Ui(); }

TextStyle Ts(float size, int weight, Color c, HAlign h = HAlign::Left) {
    TextStyle t;
    t.size = size;
    t.weight = weight;
    t.color = c;
    t.h = h;
    t.v = VAlign::Center;
    return t;
}

std::wstring Title(const View &v) { return i18n::T(v.ready ? "update.readyTitle" : "update.availableTitle", {{"version", v.version}}); }
const std::wstring &PrimaryText(const View &v) { return T(v.ready ? "update.restart" : "update.download"); }
int NoteLines(const View &v) { return (int)v.notes.size() < kMaxNotes ? (int)v.notes.size() : kMaxNotes; }

struct Layout {
    RectF icon, title, notes[kMaxNotes], link, later, primary;
};

Layout Lay(RectF r, const View &v) {
    Layout l;
    l.icon = RectF(r.x + kPad, r.y + kPad, kIcon, kIcon);
    float tx = l.icon.r() + kIconGap, tw = r.r() - kPad - tx;
    l.title = RectF(tx, r.y + kPad, tw, kTitleH);
    float y = l.title.b() + kNoteGap;
    int n = NoteLines(v);
    for (int i = 0; i < n; ++i, y += kNoteH) l.notes[i] = RectF(tx, y, tw, kNoteH);
    float bottom = std::fmax(l.icon.b(), n ? y : l.title.b());
    float by = bottom + kButtonsGap, bh = K().window.controlHeight;
    float pw = ui::ButtonWidth(PrimaryText(v)), lw = ui::ButtonWidth(T("update.later"));
    float kw = std::ceil(gfx::Measure(T("update.whatsNew"), K().fontSize.body, kRegular).w) + 2 * kLinkPadX;
    l.primary = RectF(r.r() - kPad - pw, by, pw, bh);
    l.later = RectF(l.primary.x - kButtonGap - lw, by, lw, bh);
    l.link = RectF(l.later.x - kButtonGap - kw, by, kw, bh);
    return l;
}

}  // namespace

float Margin() { return kMargin; }

SizeF Size(const View &v) {
    Layout l = Lay(RectF(0, 0, kWidth, 0), v);
    return SizeF{kWidth, std::ceil(l.primary.b() + kPad)};
}

void Draw(Canvas &c, RectF r, const View &v) {
    const auto &u = U();
    float rad = K().popover.radius;
    c.Shadow(r, rad, K().toolbar.shadowBlur, K().toolbar.shadowOffsetY, u.shadow);
    c.FillRound(r, rad, u.popoverBg);
    c.StrokeRound(r.Inflate(-0.5f), rad - 0.5f, u.border, 1);
    Layout l = Lay(r, v);
    prefs::DrawAppIcon(c, l.icon);
    TextStyle ts = Ts(K().fontSize.title, kSemibold, u.text);
    ts.ellipsis = true;
    c.Text(Title(v), l.title, ts);
    int n = NoteLines(v);
    for (int i = 0; i < n; ++i) {
        std::wstring line = v.notes[(size_t)i];
        if (i == kMaxNotes - 1 && (int)v.notes.size() > kMaxNotes) line += L"\x2026";  // 多于 3 行：第 3 行末尾截断
        TextStyle ns = Ts(K().fontSize.caption, kRegular, u.textSecondary);
        ns.ellipsis = true;
        c.Text(line, l.notes[i], ns);
    }
    // 「更新内容」：文字链接样式
    bool linkHot = v.hover == BTN_NOTES || v.pressed == BTN_NOTES;
    if (linkHot) c.FillRound(l.link, K().window.controlRadius, u.surfaceHover);
    c.Text(T("update.whatsNew"), l.link, Ts(K().fontSize.body, kRegular, linkHot ? u.accentHover : u.accent, HAlign::Center));
    ui::CtrlState lst;
    lst.hover = v.hover == BTN_LATER;
    lst.pressed = v.pressed == BTN_LATER;
    ui::DrawButton(c, l.later, T("update.later"), false, lst);
    ui::CtrlState ps;
    ps.hover = v.hover == BTN_PRIMARY;
    ps.pressed = v.pressed == BTN_PRIMARY;
    ui::DrawButton(c, l.primary, PrimaryText(v), true, ps);
}

namespace {

class CardWindow : public Window {
public:
    View view;
    LayeredSurface surface;
    UINT dpi = 96;
    POINT pos = {};  // 卡片本体左上角（屏幕像素）
    bool tracking = false;
    bool shown = false;

    void Place() {
        // 主屏（任务栏所在的那块）工作区右上角
        POINT origin = {0, 0};
        HMONITOR mon = MonitorFromPoint(origin, MONITOR_DEFAULTTOPRIMARY);
        MONITORINFO mi = {};
        mi.cbSize = sizeof mi;
        GetMonitorInfoW(mon, &mi);
        dpi = api::MonitorDpi(mon);
        float s = dpi / 96.f;
        SizeF sz = Size(view);
        pos = POINT{mi.rcWork.right - (int)std::lround((kScreenGap + sz.w) * s), mi.rcWork.top + (int)std::lround(kScreenGap * s)};
    }

    bool Open() {
        if (!hwnd_) {
            if (!CreateWin(WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, WS_POPUP, 0, 0, 1, 1, nullptr, L"LemonShot"))
                return false;
            api::ExcludeFromCapture(hwnd_);
        }
        Place();
        Render();
        SetWindowPos(hwnd_, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
        shown = true;
        return true;
    }

    void Render() {
        if (!hwnd_) return;
        float s = dpi / 96.f;
        SizeF sz = Size(view);
        int w = (int)std::ceil((sz.w + 2 * kMargin) * s), h = (int)std::ceil((sz.h + 2 * kMargin) * s);
        ID2D1RenderTarget *rt = surface.Begin(w, h, dpi);
        if (!rt) return;
        {
            Canvas c(rt);
            Draw(c, RectF(kMargin, kMargin, sz.w, sz.h), view);
        }
        int m = (int)std::lround(kMargin * s);
        surface.End(hwnd_, pos.x - m, pos.y - m, 255);
    }

    void HideWin() {
        shown = false;
        view.hover = view.pressed = BTN_NONE;
        if (GetCapture() == hwnd_) ReleaseCapture();
        if (hwnd_) ShowWindow(hwnd_, SW_HIDE);
    }

    int Hit(float x, float y) {
        SizeF sz = Size(view);
        Layout l = Lay(RectF(0, 0, sz.w, sz.h), view);
        if (l.link.Contains(x, y)) return BTN_NOTES;
        if (l.later.Contains(x, y)) return BTN_LATER;
        if (l.primary.Contains(x, y)) return BTN_PRIMARY;
        return BTN_NONE;
    }

protected:
    LRESULT Handle(UINT msg, WPARAM wp, LPARAM lp) override {
        float s = dpi / 96.f;
        float x = MouseX(lp) / s - kMargin, y = MouseY(lp) / s - kMargin;
        switch (msg) {
        case WM_MOUSEACTIVATE: return MA_NOACTIVATE;
        case WM_SETCURSOR:
            SetCursor(LoadCursorW(nullptr, MAKEINTRESOURCEW(view.hover == BTN_NOTES ? 32649 /* IDC_HAND */ : 32512 /* IDC_ARROW */)));
            return TRUE;
        case WM_MOUSEMOVE: {
            if (!tracking) {
                TRACKMOUSEEVENT tme = {sizeof tme, TME_LEAVE, hwnd_, 0};
                TrackMouseEvent(&tme);
                tracking = true;
            }
            int h = Hit(x, y);
            if (view.pressed) h = h == view.pressed ? h : BTN_NONE;
            if (h != view.hover) {
                view.hover = h;
                Render();
            }
            return 0;
        }
        case WM_MOUSELEAVE:
            tracking = false;
            if (!view.pressed && view.hover) {
                view.hover = BTN_NONE;
                Render();
            }
            return 0;
        case WM_LBUTTONDOWN: {
            int h = Hit(x, y);
            if (h) {
                SetCapture(hwnd_);
                view.pressed = view.hover = h;
                Render();
            }
            return 0;
        }
        case WM_LBUTTONUP: {
            if (GetCapture() == hwnd_) ReleaseCapture();
            int id = view.pressed;
            view.pressed = BTN_NONE;
            bool inside = id && Hit(x, y) == id;
            view.hover = Hit(x, y);
            Render();
            if (!inside) return 0;
            bool ready = view.ready;
            // 动作可能收起或换掉卡片：放在最后
            if (id == BTN_NOTES) OnWhatsNew();
            else if (id == BTN_LATER) OnLater();
            else if (id == BTN_PRIMARY) OnPrimary(ready);
            return 0;
        }
        case WM_CAPTURECHANGED:
            if ((HWND)lp != hwnd_ && view.pressed) {
                view.pressed = BTN_NONE;
                Render();
            }
            return 0;
        case WM_DISPLAYCHANGE:
        case WM_DPICHANGED:
            if (shown) {
                Place();
                Render();
            }
            return 0;
        }
        return Window::Handle(msg, wp, lp);
    }
};

CardWindow *g_card = nullptr;

}  // namespace

void Show(const View &v) {
    if (!g_card) g_card = new CardWindow();
    int hover = g_card->shown ? g_card->view.hover : BTN_NONE;
    g_card->view = v;
    g_card->view.hover = hover;
    g_card->view.pressed = BTN_NONE;
    g_card->Open();
}

void Hide() {
    if (g_card && g_card->shown) g_card->HideWin();
}

bool Visible() { return g_card && g_card->shown; }

void Rerender() {
    if (g_card && g_card->shown) {
        g_card->Place();
        g_card->Render();
    }
}

}  // namespace card
}  // namespace update
}  // namespace ls
