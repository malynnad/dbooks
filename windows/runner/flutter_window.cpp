#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "js_runtime_host.h"
#include "webview_host.h"

namespace {

// Borderless resizable frame used while a reader is open: strip the caption
// (and its border) from the normal overlapped style so the resize frame,
// maximize and Aero snap keep working. WS_VISIBLE is always preserved so the
// window never disappears when the style is swapped at runtime.
constexpr LONG_PTR kCaptionBits = WS_CAPTION | WS_BORDER | WS_DLGFRAME;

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

  if (HWND hwnd = GetHandle()) {
    base_style_ = ::GetWindowLongPtr(hwnd, GWL_STYLE);
    // dbooks draws its own top bar (brand, tabs, window controls), so the
    // native caption is stripped from launch and never restored.
    base_style_ = (base_style_ & ~kCaptionBits) | WS_VISIBLE;
    reader_chrome_hidden_ = true;
    ::SetWindowLongPtr(hwnd, GWL_STYLE, base_style_);
    ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                       SWP_FRAMECHANGED);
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

  js_runtime_host_ = std::make_unique<JsRuntimeHost>();
  js_runtime_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "dbooks/js_runtime",
          &flutter::StandardMethodCodec::GetInstance());
  js_runtime_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleJsRuntimeCall(call, std::move(result)); });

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
  if (js_runtime_channel_) {
    js_runtime_channel_->SetMethodCallHandler(nullptr);
    js_runtime_channel_.reset();
  }
  if (js_runtime_host_) {
    js_runtime_host_.reset();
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
  // Fullscreen and reader chrome control the top-level window and work for
  // every reader, including the native PDF view with no WebView2 content.
  if (method == "fullscreen") {
    SetFullscreen(BoolArg(args, "enable", true));
    result->Success();
    return;
  }
  if (method == "readerChrome") {
    SetReaderChrome(BoolArg(args, "enable", true));
    result->Success();
    return;
  }
  if (method == "drag") {
    DragWindow();
    result->Success();
    return;
  }
  if (method == "minimize") {
    if (HWND hwnd = GetHandle(); hwnd && ::IsWindow(hwnd)) {
      ::ShowWindow(hwnd, SW_MINIMIZE);
    }
    result->Success();
    return;
  }
  if (method == "close") {
    if (HWND hwnd = GetHandle(); hwnd && ::IsWindow(hwnd)) {
      ::PostMessage(hwnd, WM_CLOSE, 0, 0);
    }
    result->Success();
    return;
  }
  if (method == "toggleMaximize") {
    ToggleMaximize();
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

void FlutterWindow::HandleJsRuntimeCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const auto* arguments = std::get_if<flutter::EncodableMap>(call.arguments());
  const flutter::EncodableMap empty;
  const flutter::EncodableMap& args = arguments ? *arguments : empty;
  const std::string& method = call.method_name();

  if (method == "ensure") {
    if (!js_runtime_host_) {
      result->Error("unavailable", "JS runtime host is not available");
      return;
    }
    auto shared_result = std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(
        std::move(result));
    js_runtime_host_->EnsureCreated(
        GetHandle(), [shared_result](bool ok, const std::string& error) {
          if (ok) {
            shared_result->Success();
          } else {
            shared_result->Error("init_failed", error);
          }
        });
    return;
  }

  if (method == "evaluateRule") {
    if (!js_runtime_host_) {
      result->Error("unavailable", "JS runtime host is not available");
      return;
    }
    const std::string script = StringArg(args, "script");
    if (script.empty()) {
      result->Error("bad_args", "script is required");
      return;
    }
    // Wrap the script into the JSON envelope the host expects, escaping it.
    std::string escaped;
    escaped.reserve(script.size() + 16);
    for (const char c : script) {
      switch (c) {
        case '\\': escaped += "\\\\"; break;
        case '"': escaped += "\\\""; break;
        case '\n': escaped += "\\n"; break;
        case '\r': escaped += "\\r"; break;
        case '\t': escaped += "\\t"; break;
        default: escaped += c; break;
      }
    }
    const std::string envelope = "{\"script\":\"" + escaped + "\"}";
    auto shared_result = std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(
        std::move(result));
    js_runtime_host_->EvaluateJson(
        envelope,
        [shared_result](const std::string& json, const std::string& error) {
          if (!error.empty()) {
            shared_result->Error("eval_failed", error);
          } else {
            shared_result->Success(json);
          }
        });
    return;
  }

  if (method == "dispose") {
    result->Success();
    return;
  }

  result->NotImplemented();
}

void FlutterWindow::SetFullscreen(bool enable) {
  HWND hwnd = GetHandle();
  if (!hwnd || !::IsWindow(hwnd)) return;
  if (enable == fullscreen_) return;
  if (enable) {
    saved_style_ = base_style_;
    ::GetWindowRect(hwnd, &saved_rect_);
    // Remove caption and resizing chrome, then cover the whole monitor.
    ::SetWindowLongPtr(
        hwnd, GWL_STYLE,
        (saved_style_ &
         ~(WS_CAPTION | WS_THICKFRAME | WS_MINIMIZEBOX | WS_MAXIMIZEBOX |
           WS_SYSMENU)) |
            WS_VISIBLE);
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
    LONG_PTR style =
        reader_chrome_hidden_ ? (saved_style_ & ~kCaptionBits) : saved_style_;
    ::SetWindowLongPtr(hwnd, GWL_STYLE, style | WS_VISIBLE);
    const RECT& r = saved_rect_;
    ::SetWindowPos(hwnd, HWND_NOTOPMOST, r.left, r.top, r.right - r.left,
                   r.bottom - r.top, SWP_FRAMECHANGED | SWP_SHOWWINDOW);
  }
  fullscreen_ = enable;
  ::InvalidateRect(hwnd, nullptr, TRUE);
}

void FlutterWindow::SetReaderChrome(bool hidden) {
  // Kept for channel compatibility. The window is borderless from launch and
  // the reader shares the same custom top bar chrome, so there is nothing to
  // toggle when entering or leaving a reader.
  (void)hidden;
}

void FlutterWindow::DragWindow() {
  HWND hwnd = GetHandle();
  if (!hwnd || !::IsWindow(hwnd)) return;
  ::ReleaseCapture();
  ::SendMessage(hwnd, WM_NCLBUTTONDOWN, HTCAPTION, 0);
}

void FlutterWindow::ToggleMaximize() {
  HWND hwnd = GetHandle();
  if (!hwnd || !::IsWindow(hwnd)) return;
  ::ShowWindow(hwnd, ::IsZoomed(hwnd) ? SW_RESTORE : SW_MAXIMIZE);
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
