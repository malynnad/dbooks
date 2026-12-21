#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

class WebviewHost;
class JsRuntimeHost;

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void HandleWebviewCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleJsRuntimeCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // Toggles the top-level window between borderless fullscreen and the
  // previously saved window style/rectangle.
  void SetFullscreen(bool enable);

  // Hides the native caption/title bar while a reader is open, keeping the
  // resizable frame. Restored when the reader closes.
  void SetReaderChrome(bool hidden);

  void DragWindow();
  void ToggleMaximize();

  bool fullscreen_ = false;
  bool reader_chrome_hidden_ = false;
  LONG_PTR base_style_ = WS_OVERLAPPEDWINDOW;
  LONG_PTR saved_style_ = 0;
  RECT saved_rect_ = {};

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Embedded WebView2 control for native EPUB rendering.
  std::unique_ptr<WebviewHost> webview_host_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      webview_channel_;

  // Hidden WebView2 instance for synchronous Legado JS rule execution.
  std::unique_ptr<JsRuntimeHost> js_runtime_host_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      js_runtime_channel_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
