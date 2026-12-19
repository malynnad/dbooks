#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "webview_host.h"

namespace {

const flutter::EncodableValue* Lookup(const flutter::EncodableMap& map,
                                      const char* key) {
  const auto found = map.find(flutter::EncodableValue(std::string(key)));
  return found == map.end() ? nullptr : &found->second;
}

int IntArg(const flutter::EncodableMap& map, const char* key, int fallback) {
  const auto* value = Lookup(map, key);
  if (!value) return fallback;
  if (const auto* number = std::get_if<int32_t>(value)) return *number;
  if (const auto* wide = std::get_if<int64_t>(value)) {
    return static_cast<int>(*wide);
  }
  if (const auto* real = std::get_if<double>(value)) {
    return static_cast<int>(*real);
  }
  return fallback;
}

bool BoolArg(const flutter::EncodableMap& map, const char* key,
             bool fallback) {
  const auto* value = Lookup(map, key);
  if (!value) return fallback;
  if (const auto* flag = std::get_if<bool>(value)) return *flag;
  return fallback;
}

std::string StringArg(const flutter::EncodableMap& map, const char* key) {
  const auto* value = Lookup(map, key);
  if (!value) return std::string();
  if (const auto* text = std::get_if<std::string>(value)) return *text;
  return std::string();
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  webview_host_ = std::make_unique<WebviewHost>();
  webview_host_->SetMessageHandler([this](const std::string& message) {
    if (webview_channel_) {
      webview_channel_->InvokeMethod(
          "message", std::make_unique<flutter::EncodableValue>(message));
    }
  });
  webview_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "dbooks/webview",
          &flutter::StandardMethodCodec::GetInstance());
  webview_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleWebviewCall(call, std::move(result)); });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (webview_channel_) {
    webview_channel_->SetMethodCallHandler(nullptr);
    webview_channel_.reset();
  }
  if (webview_host_) {
    webview_host_->SetMessageHandler(nullptr);
    webview_host_.reset();
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }
  Win32Window::OnDestroy();
}

void FlutterWindow::HandleWebviewCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const auto* arguments = std::get_if<flutter::EncodableMap>(call.arguments());
  const flutter::EncodableMap empty;
  const flutter::EncodableMap& args = arguments ? *arguments : empty;
  const std::string& method = call.method_name();
  // Fullscreen controls the top-level window and works for every reader,
  // including the native PDF view which has no WebView2 host.
  if (method == "fullscreen") {
    SetFullscreen(BoolArg(args, "enable", true));
    result->Success();
    return;
  }
  if (!webview_host_) {
    result->Error("unavailable", "WebView host is not available");
    return;
  }
  if (method == "ensure") {
    webview_host_->EnsureCreated(GetHandle());
  } else if (method == "setBounds") {
    webview_host_->SetBounds(IntArg(args, "x", 0), IntArg(args, "y", 0),
                             IntArg(args, "width", 0), IntArg(args, "height", 0),
                             BoolArg(args, "visible", true));
  } else if (method == "navigate") {
    webview_host_->EnsureCreated(GetHandle());
    webview_host_->Navigate(StringArg(args, "url"));
  } else if (method == "hide") {
    webview_host_->Hide();
  } else {
    result->NotImplemented();
    return;
  }
  result->Success();
}

void FlutterWindow::SetFullscreen(bool enable) {
  HWND hwnd = GetHandle();
  if (!hwnd || !::IsWindow(hwnd)) return;
  if (enable == fullscreen_) return;
  if (enable) {
    saved_style_ = ::GetWindowLongPtr(hwnd, GWL_STYLE);
    ::GetWindowRect(hwnd, &saved_rect_);
    // Remove caption and resizing chrome, then cover the whole monitor.
    ::SetWindowLongPtr(
        hwnd, GWL_STYLE,
        saved_style_ &
            ~(WS_CAPTION | WS_THICKFRAME | WS_MINIMIZEBOX | WS_MAXIMIZEBOX |
              WS_SYSMENU));
    HMONITOR monitor = ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFO info;
    info.cbSize = sizeof(info);
    if (::GetMonitorInfo(monitor, &info)) {
      const RECT& area = info.rcMonitor;
      ::SetWindowPos(hwnd, HWND_TOP, area.left, area.top,
                     area.right - area.left, area.bottom - area.top,
                     SWP_FRAMECHANGED | SWP_SHOWWINDOW);
    }
  } else {
    ::SetWindowLongPtr(hwnd, GWL_STYLE, saved_style_);
    const RECT& r = saved_rect_;
    ::SetWindowPos(hwnd, HWND_NOTOPMOST, r.left, r.top, r.right - r.left,
                   r.bottom - r.top, SWP_FRAMECHANGED | SWP_SHOWWINDOW);
  }
  fullscreen_ = enable;
  ::InvalidateRect(hwnd, nullptr, TRUE);
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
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
    case WM_TIMER:
      if (webview_host_ && wparam == WebviewHost::kKeepOnTopTimerId) {
        webview_host_->KeepOnTop();
        return 0;
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
