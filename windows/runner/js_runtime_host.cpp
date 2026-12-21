#include "js_runtime_host.h"

#include <windows.h>
#include <shlobj.h>

#include <wrl.h>

#pragma warning(push, 0)
#include <WebView2.h>
#pragma warning(pop)

#include <cstdio>
#include <functional>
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

std::wstring JsUserDataFolder() {
  wchar_t path[MAX_PATH] = {0};
  const DWORD length =
      GetEnvironmentVariableW(L"LOCALAPPDATA", path, MAX_PATH);
  std::wstring folder;
  if (length > 0 && length < MAX_PATH) {
    folder.assign(path, length);
  } else {
    wchar_t temp[MAX_PATH] = {0};
    const DWORD n = GetTempPathW(MAX_PATH, temp);
    if (n > 0 && n < MAX_PATH) folder.assign(temp, n);
  }
  if (!folder.empty() && folder.back() != L'\\' && folder.back() != L'/') {
    folder += L'\\';
  }
  folder += L"dbooks\\JsRuntime";
  return folder;
}

// Extracts a top-level JSON string field without a full JSON parser. Values
// are limited to plain strings with standard escapes, which is all the Dart
// side sends for these fields.
std::string JsonStringField(const std::string& json, const std::string& key) {
  const std::string needle = "\"" + key + "\"";
  size_t pos = json.find(needle);
  if (pos == std::string::npos) return std::string();
  pos = json.find(':', pos + needle.size());
  if (pos == std::string::npos) return std::string();
  pos = json.find('"', pos + 1);
  if (pos == std::string::npos) return std::string();
  std::string out;
  for (size_t i = pos + 1; i < json.size(); ++i) {
    const char c = json[i];
    if (c == '\\' && i + 1 < json.size()) {
      const char n = json[i + 1];
      switch (n) {
        case 'n': out += '\n'; break;
        case 'r': out += '\r'; break;
        case 't': out += '\t'; break;
        case '"': out += '"'; break;
        case '\\': out += '\\'; break;
        case '/': out += '/'; break;
        default:
          out += '\\';
          out += n;
          break;
      }
      ++i;
      continue;
    }
    if (c == '"') break;
    out += c;
  }
  return out;
}

// Minimal JS prelude injected before every rule. It supplies the synchronous
// host objects Legado rules expect. State is held in-page and synchronised
// with Dart through the request/response JSON envelope.
const char* kHostShim = R"JS(
(function (root) {
  if (root.__legadoShim) return;
  root.__legadoShim = true;

  var __state = {
    variable: '', loginHeader: '', cache: {}, bookVariables: {}
  };

  function deepClone(v) {
    try { return JSON.parse(JSON.stringify(v)); } catch (e) { return v; }
  }

  function parseHeaders(h) {
    var out = {};
    if (!h) return out;
    if (typeof h === 'string') {
      try { out = JSON.parse(h); } catch (e) { return out; }
    } else {
      for (var k in h) out[k] = h[k];
    }
    return out;
  }

  function doRequest(url, method, headers, body) {
    var x = new XMLHttpRequest();
    try {
      x.open(method || 'GET', url, false);
      var hd = parseHeaders(headers);
      for (var k in hd) {
        try { x.setRequestHeader(k, hd[k]); } catch (e) {}
      }
      x.send(body == null ? null : body);
      return {
        status: x.status,
        bodyText: x.responseText || '',
        headers: x.getAllResponseHeaders ? x.getAllResponseHeaders() : ''
      };
    } catch (e) {
      return { status: -1, bodyText: '', headers: '', error: String(e) };
    }
  }

  function makeResponse(req) {
    return {
      body: function () { return req.bodyText || ''; },
      text: function () { return req.bodyText || ''; },
      url: function () { return req.url || ''; },
      status: function () { return req.status || 0; },
      headers: function () { return req.headers || ''; }
    };
  }

  // java.ajax accepts either (url) or (url, jsonStringConfig).
  function ajax(arg, maybeConfig) {
    var url = arg || '';
    var method = 'GET';
    var headers = null;
    var body = null;
    if (maybeConfig != null) {
      var cfg = maybeConfig;
      if (typeof cfg === 'string') {
        try { cfg = JSON.parse(cfg); } catch (e) { cfg = {}; }
      }
      if (cfg.headers) headers = cfg.headers;
      if (cfg.body) body = cfg.body;
      if (cfg.method) method = String(cfg.method).toUpperCase();
    }
    // Legado convention: "url,{...json...}" inline config.
    var comma = url.indexOf(',');
    if (comma > 0 && url.charAt(comma + 1) === '{') {
      var inlineCfg = null;
      try { inlineCfg = JSON.parse(url.substring(comma + 1)); } catch (e) {}
      if (inlineCfg) {
        url = url.substring(0, comma);
        if (inlineCfg.headers) headers = inlineCfg.headers;
        if (inlineCfg.body) body = inlineCfg.body;
        if (inlineCfg.method) method = String(inlineCfg.method).toUpperCase();
      }
    }
    var req = doRequest(url, method, headers, body);
    req.url = url;
    return makeResponse(req);
  }

  var java = {
    ajax: ajax,
    get: function (url, headers) {
      var req = doRequest(url, 'GET', headers, null);
      req.url = url;
      return makeResponse(req);
    },
    post: function (url, body, headers) {
      var req = doRequest(url, 'POST', headers, body);
      req.url = url;
      return makeResponse(req);
    },
    connect: function (arg, config) { return ajax(arg, config); },
    log: function () {
      try { console.log(Array.prototype.join.call(arguments, ' ')); } catch (e) {}
    },
    toast: function () {},
    longToast: function () {},
    startBrowser: function () {},
    getVerificationCode: function () { return ''; },
    timeFormat: function (ms) {
      try { return new Date(Number(ms)).toLocaleString('zh-CN'); }
      catch (e) { return String(ms); }
    },
    strToBytes: function (s) {
      var out = [];
      for (var i = 0; i < s.length; i++) out.push(s.charCodeAt(i) & 0xff);
      return out;
    },
    bytesToStr: function (bytes, enc) {
      var arr = new Uint8Array(bytes.length);
      for (var i = 0; i < bytes.length; i++) arr[i] = bytes[i] & 0xff;
      try { return new TextDecoder(enc || 'utf-8').decode(arr); }
      catch (e) { return String.fromCharCode.apply(null, arr); }
    },
    base64DecodeToByteArray: function (s) {
      var bin = atob(s);
      var out = [];
      for (var i = 0; i < bin.length; i++) {
        var v = bin.charCodeAt(i);
        out.push(v > 127 ? v - 256 : v);
      }
      return out;
    }
  };

  var sourceApi = {
    getVariable: function () { return __state.variable || ''; },
    setVariable: function (v) { __state.variable = String(v == null ? '' : v); },
    getLoginHeader: function () { return __state.loginHeader || ''; },
    putLoginHeader: function (v) { __state.loginHeader = String(v == null ? '' : v); },
    removeLoginHeader: function () { __state.loginHeader = ''; }
  };

  var bookApi = {
    getVariable: function (k) {
      var key = (__state.bookKey || '') + '|' + (k || '');
      return __state.bookVariables[key] || '';
    },
    putVariable: function (k, v) {
      var key = (__state.bookKey || '') + '|' + (k || '');
      __state.bookVariables[key] = String(v == null ? '' : v);
    }
  };

  var cacheApi = {
    get: function (k) { return __state.cache[k] || ''; },
    put: function (k, v) { __state.cache[k] = String(v == null ? '' : v); },
    del: function (k) { delete __state.cache[k]; }
  };

  var cookieApi = {
    getCookie: function () { return ''; },
    removeCookie: function () {},
    addCookie: function () {}
  };

  var org = {
    jsoup: {
      Jsoup: {
        parse: function (html) {
          var doc = new DOMParser().parseFromString(String(html || ''), 'text/html');
          return {
            select: function (sel) {
              var nodes = [];
              try { nodes = doc.querySelectorAll(sel); } catch (e) {}
              var arr = [];
              for (var i = 0; i < nodes.length; i++) {
                (function (node) {
                  arr.push({
                    attr: function (name) { return node.getAttribute(name) || ''; },
                    text: function () { return node.textContent || ''; },
                    html: function () { return node.innerHTML || ''; }
                  });
                })(nodes[i]);
              }
              return {
                toArray: function () { return arr; },
                first: function () { return arr.length ? arr[0] : null; },
                get: function (i) { return arr[i] || null; }
              };
            },
            text: function () { return doc.body ? doc.body.textContent || '' : ''; }
          };
        }
      }
    }
  };

  root.java = java;
  root.org = org;
  root.source = sourceApi;
  root.book = bookApi;
  root.cache = cacheApi;
  root.cookie = cookieApi;
  root.__legadoState = __state;
  root.__legadoClone = deepClone;
})(window);
)JS";

}  // namespace

struct JsRuntimeHost::Impl : public std::enable_shared_from_this<Impl> {
  HWND parent = nullptr;
  bool initializing = false;
  bool ready = false;
  ComPtr<ICoreWebView2Environment> env;
  ComPtr<ICoreWebView2Controller> controller;
  ComPtr<ICoreWebView2> webview;
  ReadyCallback ready_callback;
  EvalCallback pending_eval;
  int generation = 0;

  void Fail(const std::string& error) {
    ready = false;
    initializing = false;
    if (ready_callback) {
      auto cb = ready_callback;
      ready_callback = nullptr;
      cb(false, error);
    }
  }

  void Start(HWND parent_window, ReadyCallback callback) {
    if (ready || initializing) return;
    parent = parent_window;
    ready_callback = std::move(callback);
    initializing = true;
    const std::wstring folder = JsUserDataFolder();
    ::SHCreateDirectoryExW(nullptr, folder.c_str(), nullptr);
    std::weak_ptr<Impl> weak = weak_from_this();
    const HRESULT hr = CreateCoreWebView2EnvironmentWithOptions(
        nullptr, folder.c_str(), nullptr,
        Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
            [weak](HRESULT status, ICoreWebView2Environment* created)
                -> HRESULT {
              auto self = weak.lock();
              if (!self) return S_OK;
              if (FAILED(status) || !created) {
                self->Fail("JS WebView2 环境初始化失败");
                return S_OK;
              }
              self->env = created;
              self->CreateController();
              return S_OK;
            })
            .Get());
    if (FAILED(hr)) Fail("无法启动 JS WebView2 运行时");
  }

  void CreateController() {
    if (!env || !::IsWindow(parent)) {
      Fail("无法创建隐藏 WebView2 控制器");
      return;
    }
    std::weak_ptr<Impl> weak = weak_from_this();
    const HRESULT hr = env->CreateCoreWebView2Controller(
        parent,
        Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
            [weak](HRESULT status, ICoreWebView2Controller* created)
                -> HRESULT {
              auto self = weak.lock();
              if (!self) return S_OK;
              if (FAILED(status) || !created) {
                self->Fail("隐藏 WebView2 控件创建失败");
                return S_OK;
              }
              self->controller = created;
              self->controller->get_CoreWebView2(&self->webview);
              self->controller->put_IsVisible(FALSE);
              RECT rect = {0, 0, 1, 1};
              self->controller->put_Bounds(rect);
              self->webview->Navigate(L"about:blank");
              // Inject the synchronous host shim into every document.
              self->webview->AddScriptToExecuteOnDocumentCreated(
                  Utf8ToWide(kHostShim).c_str(), nullptr);
              self->initializing = false;
              self->ready = true;
              // Re-navigate so the shim is present in the current document.
              self->webview->Navigate(L"about:blank");
              if (self->ready_callback) {
                auto cb = self->ready_callback;
                self->ready_callback = nullptr;
                cb(true, "");
              }
              return S_OK;
            })
            .Get());
    if (FAILED(hr)) Fail("无法创建隐藏 WebView2 控件");
  }

  void RunScript(const std::string& script, EvalCallback callback) {
    if (!ready || !webview) {
      callback("", "JS 运行时未就绪");
      return;
    }
    pending_eval = std::move(callback);
    const int gen = ++generation;
    std::weak_ptr<Impl> weak = weak_from_this();
    webview->ExecuteScript(
        Utf8ToWide(script).c_str(),
        Callback<ICoreWebView2ExecuteScriptCompletedHandler>(
            [weak, gen](HRESULT status, LPCWSTR result)
                -> HRESULT {
              auto self = weak.lock();
              if (!self || gen != self->generation) return S_OK;
              auto cb = std::move(self->pending_eval);
              self->pending_eval = nullptr;
              if (!cb) return S_OK;
              if (FAILED(status) || !result) {
                cb("", "脚本执行失败");
                return S_OK;
              }
              cb(WideToUtf8(result), "");
              return S_OK;
            })
            .Get());
  }

  void Evaluate(const std::string& requestJson, EvalCallback callback) {
    const std::string script = JsonStringField(requestJson, "script");
    if (script.empty()) {
      callback("", "缺少 script 字段");
      return;
    }
    RunScript(script, std::move(callback));
  }
};

JsRuntimeHost::JsRuntimeHost() : impl_(std::make_shared<Impl>()) {}
JsRuntimeHost::~JsRuntimeHost() = default;

void JsRuntimeHost::EnsureCreated(HWND parent, ReadyCallback callback) {
  impl_->Start(parent, std::move(callback));
}

void JsRuntimeHost::EvaluateJson(const std::string& requestJson,
                                 EvalCallback callback) {
  impl_->Evaluate(requestJson, std::move(callback));
}
