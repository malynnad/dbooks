#ifndef RUNNER_JS_RUNTIME_HOST_H_
#define RUNNER_JS_RUNTIME_HOST_H_

#include <windows.h>

#include <functional>
#include <memory>
#include <string>

// Hidden WebView2 instance used solely to execute Legado book-source rules.
// It is never shown; the Dart side sends a JS program plus initial state and
// receives the rule result and mutated state back as a JSON string.
class JsRuntimeHost {
 public:
  JsRuntimeHost();
  ~JsRuntimeHost();

  JsRuntimeHost(const JsRuntimeHost&) = delete;
  JsRuntimeHost& operator=(const JsRuntimeHost&) = delete;

  using ReadyCallback = std::function<void(bool ok, const std::string& error)>;
  using EvalCallback =
      std::function<void(const std::string& json, const std::string& error)>;

  void EnsureCreated(HWND parent, ReadyCallback callback);
  void EvaluateJson(const std::string& requestJson, EvalCallback callback);

 private:
  struct Impl;
  std::shared_ptr<Impl> impl_;
};

#endif  // RUNNER_JS_RUNTIME_HOST_H_
