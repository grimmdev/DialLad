#include "flutter_window.h"

#include <dwmapi.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

#pragma comment(lib, "dwmapi.lib")

namespace {
constexpr UINT kTrayCallbackMsg = WM_APP + 100;
constexpr UINT kTrayIconId = 1;
constexpr int kMenuWidth = 268;
constexpr int kMenuHeight = 146;
constexpr int kMenuItemOpen = 1;
constexpr int kMenuItemQuit = 2;
constexpr int kDwmCornerPref = 33;      // DWMWA_WINDOW_CORNER_PREFERENCE
constexpr int kDwmCornerRound = 2;     // DWMWCP_ROUND

struct TrayPopupState {
  HWND main_hwnd = nullptr;
  bool is_dark = true;
  COLORREF accent = RGB(0x0F, 0x76, 0x6E);
  std::wstring status = L"Ready for calls";
  int hover_item = 0;
  int selected_item = 0;
};

TrayPopupState g_popup_state;

COLORREF BlendColor(COLORREF base, COLORREF tint, double alpha) {
  auto ch = [&](int b, int t) -> BYTE {
    return static_cast<BYTE>(b * (1.0 - alpha) + t * alpha);
  };
  return RGB(ch(GetRValue(base), GetRValue(tint)),
             ch(GetGValue(base), GetGValue(tint)),
             ch(GetBValue(base), GetBValue(tint)));
}

RECT GetOpenRect() { return RECT{10, 46, kMenuWidth - 10, 90}; }
RECT GetQuitRect() { return RECT{10, 94, kMenuWidth - 10, 136}; }

LRESULT CALLBACK TrayPopupProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  switch (msg) {
    case WM_MOUSEMOVE: {
      POINT pt{LOWORD(lp), HIWORD(lp)};
      int next = 0;
      RECT r_open = GetOpenRect();
      RECT r_quit = GetQuitRect();
      if (PtInRect(&r_open, pt)) next = kMenuItemOpen;
      else if (PtInRect(&r_quit, pt)) next = kMenuItemQuit;
      if (next != g_popup_state.hover_item) {
        g_popup_state.hover_item = next;
        InvalidateRect(hwnd, nullptr, FALSE);
      }
      TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd, 0};
      TrackMouseEvent(&tme);
      return 0;
    }
    case WM_MOUSELEAVE:
      if (g_popup_state.hover_item != 0) {
        g_popup_state.hover_item = 0;
        InvalidateRect(hwnd, nullptr, FALSE);
      }
      return 0;
    case WM_LBUTTONUP: {
      POINT pt{LOWORD(lp), HIWORD(lp)};
      RECT r_open = GetOpenRect();
      RECT r_quit = GetQuitRect();
      if (PtInRect(&r_open, pt)) g_popup_state.selected_item = kMenuItemOpen;
      else if (PtInRect(&r_quit, pt)) g_popup_state.selected_item = kMenuItemQuit;
      DestroyWindow(hwnd);
      return 0;
    }
    case WM_KILLFOCUS:
      DestroyWindow(hwnd);
      return 0;
    case WM_KEYDOWN:
      if (wp == VK_ESCAPE) DestroyWindow(hwnd);
      return 0;
    case WM_PAINT: {
      PAINTSTRUCT ps;
      HDC hdc = BeginPaint(hwnd, &ps);
      RECT rc{};
      GetClientRect(hwnd, &rc);

      COLORREF bg = g_popup_state.is_dark ? RGB(0x1E, 0x1F, 0x24) : RGB(0xFF, 0xFF, 0xFF);
      COLORREF fg = g_popup_state.is_dark ? RGB(0xF3, 0xF4, 0xF6) : RGB(0x18, 0x18, 0x1B);
      COLORREF muted = g_popup_state.is_dark ? RGB(0x9C, 0xA3, 0xAF) : RGB(0x6B, 0x72, 0x80);
      COLORREF border = g_popup_state.is_dark ? RGB(0x37, 0x3A, 0x42) : RGB(0xE5, 0xE7, 0xEB);
      COLORREF hover_bg = BlendColor(bg, g_popup_state.accent, g_popup_state.is_dark ? 0.28 : 0.14);

      HBRUSH bg_brush = CreateSolidBrush(bg);
      FillRect(hdc, &rc, bg_brush);
      DeleteObject(bg_brush);

      // Subtle border
      HPEN border_pen = CreatePen(PS_SOLID, 1, border);
      HGDIOBJ old_pen = SelectObject(hdc, border_pen);
      HGDIOBJ old_brush = SelectObject(hdc, GetStockObject(NULL_BRUSH));
      Rectangle(hdc, 0, 0, rc.right, rc.bottom);
      SelectObject(hdc, old_brush);
      SelectObject(hdc, old_pen);
      DeleteObject(border_pen);

      // Top accent strip
      RECT bar{1, 1, rc.right - 1, 4};
      HBRUSH accent_brush = CreateSolidBrush(g_popup_state.accent);
      FillRect(hdc, &bar, accent_brush);
      DeleteObject(accent_brush);

      SetBkMode(hdc, TRANSPARENT);
      HFONT status_font = CreateFontW(
          -16, 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
          OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
          DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
      HFONT item_font = CreateFontW(
          -18, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
          OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
          DEFAULT_PITCH | FF_SWISS, L"Segoe UI");

      // Header status label
      HGDIOBJ old_font = SelectObject(hdc, status_font);
      SetTextColor(hdc, muted);
      RECT r_hdr{18, 12, rc.right - 18, 38};
      std::wstring hdr = L"DialLad  |  " + g_popup_state.status;
      DrawTextW(hdc, hdr.c_str(), -1, &r_hdr, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);

      // Divider
      HPEN div_pen = CreatePen(PS_SOLID, 1, border);
      old_pen = SelectObject(hdc, div_pen);
      MoveToEx(hdc, 14, 41, nullptr);
      LineTo(hdc, rc.right - 14, 41);
      SelectObject(hdc, old_pen);
      DeleteObject(div_pen);

      // Draw menu items
      SelectObject(hdc, item_font);
      auto draw_item = [&](RECT r, const wchar_t* text, bool hovered, bool danger) {
        if (hovered) {
          COLORREF hbg = danger ? BlendColor(bg, RGB(0xDC, 0x26, 0x26), 0.22) : hover_bg;
          HBRUSH hb = CreateSolidBrush(hbg);
          HPEN hp = CreatePen(PS_NULL, 0, 0);
          HGDIOBJ op = SelectObject(hdc, hp);
          HGDIOBJ ob = SelectObject(hdc, hb);
          RoundRect(hdc, r.left, r.top, r.right, r.bottom, 8, 8);
          SelectObject(hdc, ob);
          SelectObject(hdc, op);
          DeleteObject(hp);
          DeleteObject(hb);
        }
        SetTextColor(hdc, hovered && danger ? RGB(0xEF, 0x44, 0x44) : fg);
        RECT tr = r;
        tr.left += 12;
        DrawTextW(hdc, text, -1, &tr, DT_LEFT | DT_VCENTER | DT_SINGLELINE);
      };

      draw_item(GetOpenRect(), L"Open DialLad", g_popup_state.hover_item == kMenuItemOpen, false);
      draw_item(GetQuitRect(), L"Quit", g_popup_state.hover_item == kMenuItemQuit, true);

      SelectObject(hdc, old_font);
      DeleteObject(status_font);
      DeleteObject(item_font);
      EndPaint(hwnd, &ps);
      return 0;
    }
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return L"";
  int len = MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, nullptr, 0);
  if (len <= 1) return L"";
  std::wstring out(len - 1, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, out.data(), len);
  return out;
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::AddTrayIcon(HWND hwnd) {
  if (tray_added_) return;
  tray_icon_.cbSize = sizeof(NOTIFYICONDATAW);
  tray_icon_.hWnd = hwnd;
  tray_icon_.uID = kTrayIconId;
  tray_icon_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  tray_icon_.uCallbackMessage = kTrayCallbackMsg;
  tray_icon_.hIcon =
      LoadIcon(GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON));
  wcscpy_s(tray_icon_.szTip, L"DialLad - Ready for calls");
  tray_added_ = Shell_NotifyIconW(NIM_ADD, &tray_icon_) != FALSE;
}

void FlutterWindow::RemoveTrayIcon() {
  if (!tray_added_) return;
  Shell_NotifyIconW(NIM_DELETE, &tray_icon_);
  tray_added_ = false;
}

void FlutterWindow::ShowWindowFromTray(HWND hwnd) {
  ShowWindow(hwnd, SW_SHOW);
  ShowWindow(hwnd, SW_RESTORE);
  SetForegroundWindow(hwnd);
}

void FlutterWindow::ShowTrayMenu(HWND hwnd) {
  static bool registered = false;
  if (!registered) {
    WNDCLASSW wc{};
    wc.lpfnWndProc = TrayPopupProc;
    wc.hInstance = GetModuleHandle(nullptr);
    wc.lpszClassName = L"DialLadTrayPopup";
    wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
    RegisterClassW(&wc);
    registered = true;
  }

  g_popup_state.main_hwnd = hwnd;
  g_popup_state.is_dark = tray_dark_;
  g_popup_state.accent = tray_accent_;
  g_popup_state.status = tray_status_;
  g_popup_state.hover_item = 0;
  g_popup_state.selected_item = 0;

  POINT pt;
  GetCursorPos(&pt);
  RECT work{};
  SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
  int x = pt.x - kMenuWidth / 2;
  int y = pt.y - kMenuHeight - 8;
  if (x + kMenuWidth > work.right) x = work.right - kMenuWidth - 8;
  if (x < work.left) x = work.left + 8;
  if (y < work.top) y = pt.y + 8;

  HWND popup = CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW, L"DialLadTrayPopup", L"",
      WS_POPUP, x, y, kMenuWidth, kMenuHeight, hwnd, nullptr,
      GetModuleHandle(nullptr), nullptr);
  if (!popup) return;

  int corner = kDwmCornerRound;
  DwmSetWindowAttribute(popup, kDwmCornerPref, &corner, sizeof(corner));
  ShowWindow(popup, SW_SHOW);
  SetForegroundWindow(popup);

  MSG msg;
  while (IsWindow(popup) && GetMessageW(&msg, nullptr, 0, 0)) {
    TranslateMessage(&msg);
    DispatchMessageW(&msg);
  }

  if (g_popup_state.selected_item == kMenuItemOpen) {
    ShowWindowFromTray(hwnd);
  } else if (g_popup_state.selected_item == kMenuItemQuit) {
    allow_close_ = true;
    DestroyWindow(hwnd);
  }
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  AddTrayIcon(GetHandle());

  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "io.loperlabs.diallad/tray",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        if (call.method_name() == "updateTheme") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (args) {
            auto dark_it = args->find(flutter::EncodableValue("isDark"));
            if (dark_it != args->end()) {
              if (auto* b = std::get_if<bool>(&dark_it->second)) {
                tray_dark_ = *b;
              }
            }
            auto color_it = args->find(flutter::EncodableValue("accentRgb"));
            if (color_it != args->end()) {
              if (auto* c = std::get_if<int32_t>(&color_it->second)) {
                tray_accent_ = RGB((*c >> 16) & 0xFF, (*c >> 8) & 0xFF, *c & 0xFF);
              } else if (auto* c64 = std::get_if<int64_t>(&color_it->second)) {
                tray_accent_ =
                    RGB((*c64 >> 16) & 0xFF, (*c64 >> 8) & 0xFF, *c64 & 0xFF);
              }
            }
            auto status_it = args->find(flutter::EncodableValue("statusText"));
            if (status_it != args->end()) {
              if (auto* s = std::get_if<std::string>(&status_it->second)) {
                tray_status_ = Utf8ToWide(*s);
                if (tray_added_) {
                  std::wstring tip = L"DialLad - " + tray_status_;
                  wcsncpy_s(tray_icon_.szTip, tip.c_str(), _TRUNCATE);
                  Shell_NotifyIconW(NIM_MODIFY, &tray_icon_);
                }
              }
            }
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
  channel.release();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  RemoveTrayIcon();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_CLOSE:
      if (!allow_close_ && tray_added_) {
        ShowWindow(hwnd, SW_HIDE);
        return 0;
      }
      break;
    case kTrayCallbackMsg:
      if (lparam == WM_LBUTTONUP || lparam == WM_LBUTTONDBLCLK) {
        ShowWindowFromTray(hwnd);
        return 0;
      } else if (lparam == WM_RBUTTONUP || lparam == WM_CONTEXTMENU) {
        ShowTrayMenu(hwnd);
        return 0;
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
