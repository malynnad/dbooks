import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

/// Drives a hidden WebView2 JavaScript runtime that executes Legado-style
/// book source rules.
///
/// Legado rules are synchronous: `java.ajax(url)` returns a body immediately,
/// `source.getVariable()` returns a string. A Dart `MethodChannel` cannot
/// answer a synchronous JS call without blocking the UI thread. The native
/// shim therefore provides those calls entirely inside WebView2:
///   * network via synchronous `XMLHttpRequest`
///   * variables / cache / cookies via an in-page store
/// Dart only injects state before a run and reads it back afterwards, so
/// there is no per-call bridge traffic.
class LegadoJsRuntime {
  LegadoJsRuntime({MethodChannel? channel, this.onLog})
    : _channel = channel ?? const MethodChannel(_channelName);

  static const _channelName = 'dbooks/js_runtime';

  final MethodChannel _channel;
  final void Function(String message)? onLog;

  /// Persisted per-source state, injected into the runtime before each run.
  final Map<String, _SourceState> _states = <String, _SourceState>{};

  bool _ready = false;
  bool _useFallback = false;

  /// True when the native WebView2 runtime is alive (rules can execute JS).
  bool get usingNativeRuntime => _ready && !_useFallback;

  Future<void> ensureReady() async {
    if (_ready) return;
    _channel.setMethodCallHandler(_onHostCall);
    try {
      await _channel.invokeMethod<void>('ensure');
      _useFallback = false;
    } on MissingPluginException {
      // No native channel: fall back to the pure-Dart evaluator so the rest
      // of the pipeline keeps working on non-Windows / test hosts.
      _useFallback = true;
    }
    _ready = true;
  }

  Future<dynamic> _onHostCall(MethodCall call) async {
    if (call.method == 'log') {
      onLog?.call(call.arguments?.toString() ?? '');
    }
    return null;
  }

  _SourceState _state(String sourceId) =>
      _states.putIfAbsent(sourceId, _SourceState.new);

  /// Runs a Legado rule script and returns its string result.
  ///
  /// [script] is the rule body (e.g. `@js:` content or the code inside
  /// `<js>...</js>`). [jsLib] is the source's shared function library.
  Future<String> evaluateRule({
    required String sourceId,
    required String script,
    String jsLib = '',
    String result = '',
    String src = '',
    String baseUrl = '',
    String key = '',
    int page = 1,
  }) async {
    await ensureReady();
    final state = _state(sourceId);
    final payload = <String, Object?>{
      'sourceId': sourceId,
      'script': script,
      'jsLib': jsLib,
      'result': result,
      'src': src,
      'baseUrl': baseUrl,
      'key': key,
      'page': page,
      'variable': state.variable,
      'loginHeader': state.loginHeader,
      'cache': state.cache,
      'bookVariables': state.bookVariables,
    };
    late final Map<String, Object?> reply;
    if (_useFallback) {
      reply = _evaluateFallback(payload);
    } else {
      final program = _buildProgram(payload);
      final raw = await _channel.invokeMethod<Object?>(
        'evaluateRule',
        <String, Object?>{'script': program},
      );
      reply = _parseReply(raw);
    }
    // Absorb state mutations made by the script so the next rule sees them.
    state.variable = reply['variable']?.toString() ?? state.variable;
    state.loginHeader = reply['loginHeader']?.toString() ?? state.loginHeader;
    final returnedCache = _stringMap(reply['cache']);
    state.cache = <String, String>{...state.cache, ...returnedCache};
    final returnedBookVars = _stringMap(reply['bookVariables']);
    state.bookVariables = <String, String>{
      ...state.bookVariables,
      ...returnedBookVars,
    };
    return reply['result']?.toString() ?? '';
  }

  static Map<String, String> _stringMap(Object? value) {
    if (value is! Map) return <String, String>{};
    return {
      for (final entry in value.entries)
        entry.key.toString(): entry.value.toString(),
    };
  }

  /// Builds a self-contained JS program. The native shim (injected at document
  /// creation) supplies `java`, `source`, `book`, `cache`, `org`. This program
  /// only restores per-run state, defines the source's jsLib and inputs, runs
  /// the rule, and returns state + result as a JSON string.
  static String _buildProgram(Map<String, Object?> payload) {
    final js = <String>[
      '(function(){',
      'var __s = window.__legadoState;',
      '__s.variable = ${_lit(payload['variable'])};',
      '__s.loginHeader = ${_lit(payload['loginHeader'])};',
      '__s.bookKey = ${_lit(payload['sourceId'])};',
      '__s.cache = ${_mapLit(_stringMap(payload['cache']))};',
      '__s.bookVariables = ${_mapLit(_stringMap(payload['bookVariables']))};',
      'var key = ${_lit(payload['key'])};',
      'var page = ${payload['page'] ?? 1};',
      'var src = ${_lit(payload['src'])};',
      'var baseUrl = ${_lit(payload['baseUrl'])};',
      'var result = ${_lit(payload['result'])};',
      'var bookUrl = ${_lit(payload['sourceId'])};',
    ];
    final jsLib = payload['jsLib']?.toString() ?? '';
    if (jsLib.trim().isNotEmpty) js.add(jsLib);
    js.add(payload['script']?.toString() ?? '');
    js.add(
      'return JSON.stringify({'
      'result: result == null ? "" : (typeof result === "string" ? result : JSON.stringify(result)),'
      'variable: __s.variable || "",'
      'loginHeader: __s.loginHeader || "",'
      'cache: __s.cache || {},'
      'bookVariables: __s.bookVariables || {}'
      '});',
    );
    js.add('})()');
    final body = js.join('\n');
    // Legado jsLib functions commonly do `const {java, source} = this;`,
    // relying on `this` being the injected host object. WebView2's
    // ExecuteScript runs in strict mode, where a plain call binds `this` to
    // undefined. Re-entering through `new Function` yields a sloppy-mode
    // function tree, so those functions see `this === window` (the shim hangs
    // java/source/book/cache off window) and resolve correctly.
    return 'new Function("window", ' + _lit('return ' + body) + ')(window)';
  }

  /// JSON-encodes a Dart value into a JS literal.
  static String _lit(Object? value) => jsonEncode(value ?? '');

  static String _mapLit(Map<String, String> map) => jsonEncode(map);

  static Map<String, Object?> _parseReply(Object? raw) {
    if (raw == null) return <String, Object?>{};
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    // WebView2's ExecuteScript JSON-encodes a script's string result. Our
    // program returns JSON.stringify({...}) — a string — so it comes back as
    // a quoted JSON string ("{\"result\":...}") that must be decoded twice.
    // The previous version only unwrapped inside the FormatException branch,
    // so the common (successful) path silently produced an empty map — which
    // is exactly why a healthy engine reported "(无返回)" for `6*7`.
    Object? value = raw.toString();
    for (var i = 0; i < 4 && value is String; i++) {
      final text = value.trim();
      if (text.isEmpty) break;
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) {
          return decoded.map((k, v) => MapEntry(k.toString(), v));
        }
        value = decoded;
      } on FormatException {
        break;
      }
    }
    return <String, Object?>{};
  }

  /// A deliberately small fallback for hosts without the native runtime.
  /// It evaluates `{{...}}` variable substitutions and returns the literal
  /// script; full JS execution is only available with WebView2.
  Map<String, Object?> _evaluateFallback(Map<String, Object?> payload) {
    final script = payload['script']?.toString() ?? '';
    final variable = payload['variable']?.toString() ?? '';
    final key = payload['key']?.toString() ?? '';
    final page = payload['page'] is num ? (payload['page'] as num).toInt() : 1;
    // The URL resolver wraps placeholders in a `result = __u.replace(...)` JS
    // program. Recognise that shape and substitute the common placeholders so
    // simple sources still work without the native runtime.
    final embedded = RegExp(r'var __u = (".*");').firstMatch(script)?.group(1);
    String result;
    if (embedded != null) {
      String decoded;
      try {
        decoded = jsonDecode(embedded) as String;
      } catch (_) {
        decoded = embedded;
      }
      decoded = decoded.replaceAllMapped(
        RegExp(r'\{\{\s*([^{}]+?)\s*\}\}'),
        (m) {
          final expr = m.group(1)!.trim();
          if (expr == 'key') return key;
          if (expr == 'page') return '$page';
          final arithmetic = RegExp(r'^page\s*([+-])\s*(\d+)$').firstMatch(expr);
          if (arithmetic != null) {
            final n = int.parse(arithmetic.group(2)!);
            return '${arithmetic.group(1) == '-' ? page - n : page + n}';
          }
          // Unknown function-style placeholders (GetUL(), Sort(), ...) cannot
          // be evaluated without JS — drop them rather than leave `{{` in URL.
          return '';
        },
      );
      result = decoded;
    } else {
      result = script.replaceAllMapped(
        RegExp(r'\{\{\s*key\s*\}\}'),
        (_) => key,
      );
    }
    onLog?.call('JS 执行器降级模式：仅替换基础占位符（GetUL/Sort/JS 规则不可用）');
    return {
      'result': result,
      'variable': variable,
      'loginHeader': payload['loginHeader'] ?? '',
      'cache': payload['cache'] ?? <String, String>{},
      'bookVariables': payload['bookVariables'] ?? <String, String>{},
    };
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
    if (!_useFallback) {
      unawaited(_channel.invokeMethod<void>('dispose').catchError((Object _) {}));
    }
    _ready = false;
  }
}

class _SourceState {
  String variable = '';
  String loginHeader = '';
  Map<String, String> cache = <String, String>{};
  Map<String, String> bookVariables = <String, String>{};
}
