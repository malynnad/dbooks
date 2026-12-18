#ifndef RUNNER_WEBVIEW_HOST_H_
#define RUNNER_WEBVIEW_HOST_H_

#include <windows.h>

#include <functional>
#include <memory>
#include <string>

// Hosts a single embedded WebView2 control inside the Flutter window.
//
// The control is a native child window positioned by Flutter through
// `SetBounds` (physical pixels relative to the main window's client area).
// WebView2 is created lazily on first use and reused across books; callers
// show/hide it as the EPUB reader page enters and leaves the widget tree.
class WebviewHost {
 public:
  WebviewHost();
  ~WebviewHost();

  WebviewHost(const WebviewHost&) = delete;
  WebviewHost& operator=(const WebviewHost&) = delete;

  // Receives UTF-8 JSON strings posted by the page via
  // window.chrome.webview.postMessage.
  void SetMessageHandler(std::function<void(const std::string&)> handler);

  // Creates the WebView2 environment/controller on |parent| if needed.
  void EnsureCreated(HWND parent);

  // Applies physical-pixel bounds and visibility.
  void SetBounds(int x, int y, int width, int height, bool visible);

  // Navigates to an http(s) URL; queued until the controller is ready.
  void Navigate(const std::string& url);

  // Hides the control and releases page resources.
  void Hide();

 private:
  struct Impl;
  std::shared_ptr<Impl> impl_;
};

#endif  // RUNNER_WEBVIEW_HOST_H_
