#include "webview_host.h"

#include <shlobj.h>
#include <shellapi.h>
#include <objbase.h>
#include <wrl.h>

#pragma warning(push, 0)
#include <WebView2.h>
#pragma warning(pop)

#include <cstdio>
#include <string>
#include <utility>

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

namespace {

std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int length = MultiByteToWideChar(
      CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
  if (length <= 0) return std::wstring();
  std::wstring wide(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      wide.data(), length);
  return wide;
}

std::string WideToUtf8(const std::wstring& text) {
  if (text.empty()) return std::string();
  const int length = WideCharToMultiByte(CP_UTF8, 0, text.data(),
                                         static_cast<int>(text.size()),
                                         nullptr, 0, nullptr, nullptr);
  if (length <= 0) return std::string();
  std::string narrow(static_cast<size_t>(length), '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      narrow.data(), length, nullptr, nullptr);
  return narrow;
}

std::string JsonEscape(const std::string& text) {
  std::string escaped;
  escaped.reserve(text.size() + 8);
  for (const char value : text) {
    switch (value) {
      case '\\':
        escaped += "\\\\";
        break;
      case '"':
        escaped += "\\\"";
        break;
      case '\n':
        escaped += "\\n";
        break;
      case '\r':
        escaped += "\\r";
        break;
      case '\t':
        escaped += "\\t";
        break;
      default:
        if (static_cast<unsigned char>(value) < 0x20) {
          char buffer[8];
          std::snprintf(buffer, sizeof(buffer), "\\u%04x",
                        static_cast<unsigned char>(value));
          escaped += buffer;
        } else {
          escaped += value;
        }
    }
  }
  return escaped;
}

std::wstring UserDataFolder() {
  wchar_t path[MAX_PATH] = {0};
  const DWORD length =
      GetEnvironmentVariableW(L"LOCALAPPDATA", path, MAX_PATH);
  std::wstring folder;
  if (length > 0 && length < MAX_PATH) {
    folder.assign(path, length);
  } else {
    wchar_t temp[MAX_PATH] = {0};
    const DWORD temp_length = GetTempPathW(MAX_PATH, temp);
    if (temp_length > 0 && temp_length < MAX_PATH) {
      folder.assign(temp, temp_length);
    }
  }
  if (!folder.empty() && folder.back() != L'\\' && folder.back() != L'/') {
    folder += L'\\';
  }
  folder += L"dbooks\\WebView2";
  return folder;
}

double WindowScaleFor(HWND window) {
  using GetDpiForWindowFn = UINT(WINAPI*)(HWND);
  static const GetDpiForWindowFn get_dpi_for_window =
      reinterpret_cast<GetDpiForWindowFn>(::GetProcAddress(
          ::GetModuleHandleW(L"user32.dll"), "GetDpiForWindow"));
  UINT dpi = 96;
  if (get_dpi_for_window && window && ::IsWindow(window)) {
    const UINT value = get_dpi_for_window(window);
    if (value > 0) dpi = value;
  }
  return static_cast<double>(dpi) / 96.0;
}

}  // namespace

struct WebviewHost::Impl : public std::enable_shared_from_this<Impl> {
  HWND parent = nullptr;
  bool initializing = false;
  bool ready = false;
  bool visible = false;
  bool has_bounds = false;
  RECT bounds = {0, 0, 0, 0};
  std::wstring pending_url;
  std::function<void(const std::string&)> on_message;
  ComPtr<ICoreWebView2Environment> env;
  ComPtr<ICoreWebView2Controller> controller;
  ComPtr<ICoreWebView2> webview;
  EventRegistrationToken message_token = {};
  EventRegistrationToken window_token = {};
  EventRegistrationToken navigation_token = {};
  bool has_message_token = false;
  bool has_window_token = false;
  bool has_navigation_token = false;
  bool keep_on_top_timer = false;

  // WebView2 creates a direct child window of |parent| that hosts its content.
  HWND FindWebviewChild() const {
    if (!parent || !::IsWindow(parent)) return nullptr;
    for (HWND child = ::GetWindow(parent, GW_CHILD); child;
         child = ::GetWindow(child, GW_HWNDNEXT)) {
      wchar_t name[64] = {0};
      if (::GetClassNameW(child, name, 64) <= 0) continue;
      if (std::wstring(name) == L"Chrome_WidgetWin_0") return child;
    }
    return nullptr;
  }

  void SetKeepOnTopTimer(bool enabled) {
    if (enabled) {
      if (!keep_on_top_timer && parent && ::IsWindow(parent)) {
        keep_on_top_timer =
            ::SetTimer(parent, WebviewHost::kKeepOnTopTimerId, 200, nullptr) !=
            0;
      }
    } else if (keep_on_top_timer) {
      if (parent && ::IsWindow(parent)) {
        ::KillTimer(parent, WebviewHost::kKeepOnTopTimerId);
      }
      keep_on_top_timer = false;
    }
  }

  void Notify(const std::string& message) {
    if (on_message) on_message(message);
  }

  void Fail(const std::string& message) {
    initializing = false;
    ready = false;
    Notify("{\"type\":\"host-error\",\"message\":\"" + JsonEscape(message) +
           "\"}");
  }

  void KeepOnTop() {
    if (!ready || !visible || !parent || !::IsWindow(parent)) return;
    HWND child = FindWebviewChild();
    if (!child || !::IsWindowVisible(child)) return;
    HWND top = ::GetWindow(parent, GW_CHILD);
    if (top == child) return;
    // Raise only when another visible sibling (the Flutter view) sits above.
    bool covered = false;
    for (HWND window = top; window && window != child;
         window = ::GetWindow(window, GW_HWNDNEXT)) {
      if (::IsWindowVisible(window)) {
        covered = true;
        break;
      }
    }
    if (!covered) return;
    ::SetWindowPos(child, HWND_TOP, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE |
                       SWP_NOOWNERZORDER | SWP_NOSENDCHANGING);
  }

  // WebView2 defaults its rasterization scale to 1.0, so on a scaled (125% /
  // 150%) display the page is rasterized at 1x and stretched by the window,
  // which makes text look blurry and jagged. Match the window DPI instead.
  void ApplyRasterizationScale() {
    if (!controller || !parent) return;
    const double scale = WindowScaleFor(parent);
    if (scale <= 0) return;
    // RasterizationScale lives on ICoreWebView2Controller3; older runtimes
    // simply keep the default (1.0) instead of failing.
    ComPtr<ICoreWebView2Controller3> controller3;
    if (SUCCEEDED(controller.As(&controller3)) && controller3) {
      controller3->put_RasterizationScale(scale);
    }
  }

  void ApplyVisibility() {
    if (!controller) return;
    ApplyRasterizationScale();
    controller->put_IsVisible(visible ? TRUE : FALSE);
    if (visible) {
      controller->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
      KeepOnTop();
      SetKeepOnTopTimer(true);
    } else {
      SetKeepOnTopTimer(false);
    }
  }

  void ApplyBounds() {
    if (!controller) return;
    // Re-applied with every bounds update so moving between monitors with a
    // different DPI scale keeps the text crisp.
    ApplyRasterizationScale();
    if (!has_bounds) return;
    controller->put_Bounds(bounds);
  }

  void AttachWebview() {
    if (!webview) return;
    ComPtr<ICoreWebView2Settings> settings;
    if (SUCCEEDED(webview->get_Settings(&settings)) && settings) {
      settings->put_AreDefaultContextMenusEnabled(FALSE);
      settings->put_AreDevToolsEnabled(FALSE);
      settings->put_IsStatusBarEnabled(FALSE);
      settings->put_IsZoomControlEnabled(FALSE);
      settings->put_IsBuiltInErrorPageEnabled(FALSE);
      settings->put_AreDefaultScriptDialogsEnabled(FALSE);
    }
    std::weak_ptr<Impl> weak = weak_from_this();
    EventRegistrationToken token = {};
    const HRESULT message_result = webview->add_WebMessageReceived(
        Callback<ICoreWebView2WebMessageReceivedEventHandler>(
            [weak](ICoreWebView2* sender,
                   ICoreWebView2WebMessageReceivedEventArgs* args) -> HRESULT {
              auto self = weak.lock();
              if (!self) return S_OK;
              LPWSTR raw = nullptr;
              if (SUCCEEDED(args->TryGetWebMessageAsString(&raw)) && raw) {
                self->Notify(WideToUtf8(raw));
                CoTaskMemFree(raw);
              }
              return S_OK;
            })
            .Get(),
        &token);
    if (SUCCEEDED(message_result)) {
      message_token = token;
      has_message_token = true;
    }
    const HRESULT window_result = webview->add_NewWindowRequested(
        Callback<ICoreWebView2NewWindowRequestedEventHandler>(
            [weak](ICoreWebView2* sender,
                   ICoreWebView2NewWindowRequestedEventArgs* args) -> HRESULT {
              auto self = weak.lock();
              if (!self) return S_OK;
              args->put_Handled(TRUE);
              LPWSTR uri = nullptr;
              if (SUCCEEDED(args->get_Uri(&uri)) && uri) {
                const std::wstring target(uri);
                CoTaskMemFree(uri);
                if (target.rfind(L"http://", 0) == 0 ||
                    target.rfind(L"https://", 0) == 0) {
                  ShellExecuteW(nullptr, L"open", target.c_str(), nullptr,
                                nullptr, SW_SHOWNORMAL);
                }
              }
              return S_OK;
            })
            .Get(),
        &token);
    if (SUCCEEDED(window_result)) {
      window_token = token;
      has_window_token = true;
    }
    const HRESULT navigation_result = webview->add_NavigationCompleted(
        Callback<ICoreWebView2NavigationCompletedEventHandler>(
            [weak](ICoreWebView2* sender,
                   ICoreWebView2NavigationCompletedEventArgs* args) -> HRESULT {
              auto self = weak.lock();
              if (!self) return S_OK;
              BOOL success = FALSE;
              args->get_IsSuccess(&success);
              if (!success) {
                COREWEBVIEW2_WEB_ERROR_STATUS status =
                    COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
                args->get_WebErrorStatus(&status);
                self->Notify("{\"type\":\"nav-failed\",\"status\":" +
                             std::to_string(static_cast<int>(status)) + "}");
              }
              return S_OK;
            })
            .Get(),
        &token);
    if (SUCCEEDED(navigation_result)) {
      navigation_token = token;
      has_navigation_token = true;
    }
  }

  void Start(const HWND parent_window) {
    parent = parent_window;
    if (ready || initializing) return;
    initializing = true;
    const std::wstring folder = UserDataFolder();
    ::SHCreateDirectoryExW(nullptr, folder.c_str(), nullptr);
    std::weak_ptr<Impl> weak = weak_from_this();
    const HRESULT result = CreateCoreWebView2EnvironmentWithOptions(
        nullptr, folder.c_str(), nullptr,
        Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
            [weak](HRESULT status, ICoreWebView2Environment* environment)
                -> HRESULT {
              auto self = weak.lock();
              if (!self) return S_OK;
              if (FAILED(status) || !environment) {
                self->Fail(
                    "WebView2 环境初始化失败，请确认已安装 Microsoft Edge "
                    "WebView2 运行时");
                return S_OK;
              }
              self->env = environment;
              self->CreateController();
              return S_OK;
            })
            .Get());
    if (FAILED(result)) {
      Fail("无法启动 WebView2 运行时");
    }
  }

  void CreateController() {
    if (!env || !::IsWindow(parent)) {
      Fail("无法创建 WebView2 视图");
      return;
    }
    std::weak_ptr<Impl> weak = weak_from_this();
    const HRESULT result = env->CreateCoreWebView2Controller(
        parent,
        Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
            [weak](HRESULT status, ICoreWebView2Controller* created) -> HRESULT {
              auto self = weak.lock();
              if (!self) return S_OK;
              if (FAILED(status) || !created) {
                self->Fail("WebView2 控件创建失败");
                return S_OK;
              }
              self->controller = created;
              self->controller->get_CoreWebView2(&self->webview);
              self->AttachWebview();
              self->initializing = false;
              self->ready = true;
              self->controller->put_IsVisible(FALSE);
              self->ApplyBounds();
              self->Notify("{\"type\":\"host-ready\"}");
              if (!self->pending_url.empty()) {
                const std::wstring url = self->pending_url;
                self->pending_url.clear();
                if (self->webview) self->webview->Navigate(url.c_str());
              }
              if (self->visible) self->ApplyVisibility();
              return S_OK;
            })
            .Get());
    if (FAILED(result)) {
      Fail("无法创建 WebView2 控件");
    }
  }

  void Release() {
    SetKeepOnTopTimer(false);
    on_message = nullptr;
    if (webview) {
      if (has_message_token) {
        webview->remove_WebMessageReceived(message_token);
      }
      if (has_window_token) {
        webview->remove_NewWindowRequested(window_token);
      }
      if (has_navigation_token) {
        webview->remove_NavigationCompleted(navigation_token);
      }
    }
    has_message_token = false;
    has_window_token = false;
    has_navigation_token = false;
    if (controller) {
      controller->Close();
    }
    webview.Reset();
    controller.Reset();
    env.Reset();
    ready = false;
    initializing = false;
  }
};

WebviewHost::WebviewHost() : impl_(std::make_shared<Impl>()) {}

WebviewHost::~WebviewHost() {
  if (impl_) {
    impl_->Release();
    impl_.reset();
  }
}

void WebviewHost::SetMessageHandler(
    std::function<void(const std::string&)> handler) {
  impl_->on_message = std::move(handler);
}

void WebviewHost::EnsureCreated(HWND parent) {
  if (!::IsWindow(parent)) return;
  impl_->Start(parent);
}

void WebviewHost::SetBounds(int x, int y, int width, int height, bool visible) {
  impl_->bounds.left = x;
  impl_->bounds.top = y;
  impl_->bounds.right = x + (width > 0 ? width : 0);
  impl_->bounds.bottom = y + (height > 0 ? height : 0);
  impl_->has_bounds = true;
  const bool was_visible = impl_->visible;
  impl_->visible = visible;
  impl_->ApplyBounds();
  if (impl_->ready && visible != was_visible) {
    impl_->ApplyVisibility();
  } else if (impl_->ready && visible) {
    impl_->KeepOnTop();
  }
}

void WebviewHost::KeepOnTop() {
  impl_->KeepOnTop();
}

void WebviewHost::Navigate(const std::string& url) {
  const std::wstring wide = Utf8ToWide(url);
  if (impl_->ready && impl_->webview) {
    impl_->webview->Navigate(wide.c_str());
  } else {
    impl_->pending_url = wide;
  }
}

void WebviewHost::Hide() {
  // Only hide the controller. The page must stay loaded: Flutter dialogs
  // (font picker, settings) are shown on top while WebView2 is hidden and
  // dismissed back to the same reading position.
  impl_->visible = false;
  impl_->SetKeepOnTopTimer(false);
  if (impl_->controller) {
    impl_->controller->put_IsVisible(FALSE);
  }
  // Hand keyboard focus back to the Flutter view; otherwise the hidden
  // WebView2 keeps it and Esc / Space / Enter stop reaching the shelf.
  if (impl_->parent && ::IsWindow(impl_->parent)) {
    ::SetFocus(impl_->parent);
  }
}
