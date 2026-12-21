import 'dart:convert';
import 'dart:io';

import 'package:dbooks/book_source.dart';
import 'package:dbooks/book_source_js_runtime.dart';
import 'package:dbooks/book_source_rule.dart';

/// A parsed online book, produced by applying a source's rules.
class LegadoBook {
  const LegadoBook({
    required this.url,
    required this.name,
    this.author = '',
    this.coverUrl = '',
    this.intro = '',
    this.kind = '',
    this.wordCount = '',
    this.lastChapter = '',
  });

  final String url;
  final String name;
  final String author;
  final String coverUrl;
  final String intro;
  final String kind;
  final String wordCount;
  final String lastChapter;
}

class LegadoChapter {
  const LegadoChapter({
    required this.title,
    required this.url,
    this.isVip = false,
    this.isVolume = false,
    this.updateTime = '',
  });

  final String title;
  final String url;
  final bool isVip;
  final bool isVolume;
  final String updateTime;
}

class LegadoContent {
  const LegadoContent({required this.text, this.nextUrl = ''});
  final String text;
  final String nextUrl;
}

/// Executes the four-step online reading chain (search / info / toc / content)
/// against a [BookSource], using [LegadoJsRuntime] for JS rules and a plain
/// [HttpClient] for fetching. All network is isolated here so tests can inject
/// a fake [fetcher].
/// A synthetic browser user-agent. Many novel sites refuse requests without
/// one, so supply it by default while still letting callers override headers.
const _defaultUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

class BookSourceService {
  BookSourceService({LegadoJsRuntime? runtime, this.fetcher, this.onLog})
    : runtime = runtime ?? LegadoJsRuntime();

  final LegadoJsRuntime runtime;
  final Future<String> Function(
    String url, {
    Map<String, String>? headers,
  })? fetcher;

  /// Receives step-by-step diagnostics so UI can surface where a chain fails.
  final void Function(String message)? onLog;

  final _engine = BookRuleEngine();
  HttpClient? _client;

  void _log(String message) => onLog?.call(message);

  Future<String> _fetch(String url, {Map<String, String>? headers}) async {
    if (fetcher != null) return fetcher!(url, headers: headers);
    final client = _client ??= HttpClient();
    final uri = Uri.parse(url);
    final request = await client.getUrl(uri);
    request.headers.set('User-Agent', _defaultUserAgent);
    if (headers != null) {
      headers.forEach(request.headers.set);
    }
    final response = await request.close();
    _log('  HTTP ${response.statusCode} · ${uri.host}');
    // Most Legado sources are UTF-8; honour a declared charset when present.
    final declared = response.headers.contentType?.charset;
    final encoding = (declared == null
        ? utf8
        : Encoding.getByName(declared) ?? utf8);
    return response.transform(encoding.decoder).join();
  }

  /// Resolves a Legado `searchUrl` into a concrete, fetchable URL.
  ///
  /// Handles three shapes:
  ///  * plain URL with `{{...}}` placeholders (`GetUL()`, `Sort()`, `{{page}}`)
  ///  * a whole `@js:` / `<js>` expression that returns the URL
  ///  * JS functions (`GetUL`, `Sort`) defined in the source's `jsLib`
  Future<String> _resolveUrl(
    BookSource source,
    String template, {
    String key = '',
    int page = 1,
  }) async {
    final trimmed = template.trim();
    final isJsRule =
        trimmed.startsWith('@js:') || trimmed.startsWith('<js>');

    String program;
    if (isJsRule) {
      // The entire searchUrl is a JS expression; evaluate it and take `result`.
      var body = trimmed;
      if (body.startsWith('@js:')) {
        body = body.substring(4);
      } else {
        final end = body.lastIndexOf('</js>');
        if (end > 4) body = body.substring(4, end);
      }
      // Legado allows `@js: function(){...}` — invoke it and use its return.
      final bodyTrim = body.trim();
      if (bodyTrim.startsWith('function') && !bodyTrim.endsWith(')()')) {
        // `@js:function(){...}` without an invocation — call it.
        program = 'result = ($bodyTrim)();';
      } else {
        // Already self-invoking (`function(){...}()`) or a plain expression.
        program = 'result = $bodyTrim;';
      }
    } else {
      if (!template.contains('{{')) return template;
      program = _substituteProgram(template);
    }
    var value = await runtime.evaluateRule(
      sourceId: source.id,
      script: program,
      jsLib: source.jsLib,
      key: key,
      page: page,
    );
    // A JS URL may itself contain {{...}} (e.g. {{encodeURIComponent(key)}}).
    if (value.contains('{{')) {
      value = await runtime.evaluateRule(
        sourceId: source.id,
        script: _substituteProgram(value),
        jsLib: source.jsLib,
        key: key,
        page: page,
      );
    }
    // If the JS runtime is unavailable, a @js: searchUrl cannot be turned into
    // a URL at all — surface that instead of passing literal JS to HttpClient.
    if (value.isEmpty && isJsRule && !runtime.usingNativeRuntime) {
      _log('警告: JS 执行器不可用，无法解析 @js: 搜索地址');
      return '';
    }
    return value.isEmpty ? template : value;
  }

  /// Builds a JS program that assigns the placeholder-substituted URL to
  /// `result`, which the host reads back after evaluation.
  static String _substituteProgram(String template) =>
      'var __u = ' + _jsStringLiteral(template) + ';\n'
      'result = __u.replace(/\\{\\{([\\s\\S]*?)\\}\\}/g, function(_, code){'
      'try { var v = eval(code.trim()); return v == null ? "" : String(v); }'
      'catch(e) { return ""; }'
      '});';

  /// Runs a rule string against [input], dispatching JS rules to the runtime
  /// and standard rules to the local engine.
  Future<List<String>> _eval(
    BookSource source,
    String rule,
    String input, {
    String src = '',
    String baseUrl = '',
    String result = '',
  }) async {
    if (rule.trim().isEmpty) return const <String>[];
    final trimmed = rule.trim();
    final isJs = trimmed.startsWith('@js:') ||
        trimmed.startsWith('<js>') ||
        trimmed.startsWith(r'{{');
    if (isJs) {
      var script = trimmed;
      if (script.startsWith('@js:')) {
        script = script.substring(4);
      } else if (script.startsWith('<js>')) {
        final end = script.lastIndexOf('</js>');
        if (end > 4) script = script.substring(4, end);
      }
      final value = await runtime.evaluateRule(
        sourceId: source.id,
        script: script,
        jsLib: source.jsLib,
        result: result.isEmpty ? input : result,
        src: src,
        baseUrl: baseUrl,
      );
      return value.isEmpty ? const <String>[] : <String>[value];
    }
    final parsed = await _engine.evaluate(rule, input);
    return parsed.values;
  }

  Future<List<LegadoBook>> search(BookSource source, String keyword,
      {int page = 1}) async {
    if (!source.enabled || !source.supportsSearch) {
      _log('书源未启用或未配置搜索地址');
      return const <LegadoBook>[];
    }
    _log('JS 执行器: ${runtime.usingNativeRuntime ? '原生 WebView2' : '降级模式（无 JS）'}');
    // Self-check: prove the JS engine actually evaluates, not just compiles.
    if (runtime.usingNativeRuntime) {
      final probe = await runtime.evaluateRule(
        sourceId: source.id,
        script: 'result = String(6 * 7);',
      );
      _log('JS 自检 6*7 = ${probe.isEmpty ? '(无返回)' : probe}'
          '${probe == '42' ? ' ✓' : ' ✗ 执行器异常'}');
    }
    final template = source.searchUrl;
    _log('搜索模板: $template');
    final url = await _resolveUrl(source, template, key: keyword, page: page);
    _log('解析后地址: $url');
    if (url.isEmpty || url.contains('{{') || url.trimLeft().startsWith('@js:')) {
      _log('地址未解析成功，终止请求');
      return const <LegadoBook>[];
    }
    String html;
    try {
      html = await _fetch(url);
    } catch (error) {
      _log('请求失败: $error');
      rethrow;
    }
    _log('响应长度: ${html.length} 字符');
    final bookListRule = source.ruleSearch['bookList'] ?? '';
    _log('列表规则: $bookListRule');
    final items = await _eval(source, bookListRule, html);
    _log('匹配到 ${items.length} 个条目');
    final books = <LegadoBook>[];
    for (final item in items) {
      final name = _first(await _eval(source, source.ruleSearch['name'] ?? '', item,
          src: item));
      if (name.isEmpty) continue;
      final url = _first(await _eval(source, source.ruleSearch['bookUrl'] ?? '', item,
          src: item));
      books.add(
        LegadoBook(
          url: url,
          name: name,
          author: _first(await _eval(source, source.ruleSearch['author'] ?? '', item,
              src: item)),
          coverUrl: _first(await _eval(source, source.ruleSearch['coverUrl'] ?? '', item,
              src: item)),
          intro: _first(await _eval(source, source.ruleSearch['intro'] ?? '', item,
              src: item)),
          kind: _first(await _eval(source, source.ruleSearch['kind'] ?? '', item,
              src: item)),
          wordCount: _first(await _eval(source, source.ruleSearch['wordCount'] ?? '', item,
              src: item)),
        ),
      );
    }
    return books;
  }

  Future<LegadoBook?> bookInfo(BookSource source, LegadoBook seed) async {
    final rules = source.ruleBookInfo;
    final init = rules['init'];
    var result = seed.url;
    if (init != null && init.trim().isNotEmpty) {
      final values = await _eval(source, init, seed.url, result: seed.url);
      if (values.isNotEmpty) result = values.first;
    }
    final name = _first(await _eval(source, rules['name'] ?? '', result,
        src: result, result: result));
    return LegadoBook(
      url: seed.url,
      name: name.isEmpty ? seed.name : name,
      author: _first(await _eval(source, rules['author'] ?? '', result,
          src: result, result: result)),
      coverUrl: _first(await _eval(source, rules['coverUrl'] ?? '', result,
          src: result, result: result)),
      intro: _first(await _eval(source, rules['intro'] ?? '', result,
          src: result, result: result)),
      kind: _first(await _eval(source, rules['kind'] ?? '', result,
          src: result, result: result)),
      wordCount: _first(await _eval(source, rules['wordCount'] ?? '', result,
          src: result, result: result)),
      lastChapter: _first(await _eval(source, rules['lastChapter'] ?? '', result,
          src: result, result: result)),
    );
  }

  Future<List<LegadoChapter>> toc(BookSource source, LegadoBook book) async {
    final rules = source.ruleToc;
    var tocUrl = book.url;
    final declared = rules['chapterList'];
    final init = rules['preUpdateJs'];
    if (init != null && init.trim().isNotEmpty) {
      await _eval(source, init, tocUrl, result: tocUrl);
    }
    final raw = await _fetch(tocUrl);
    final chapters = <LegadoChapter>[];
    if (declared != null && declared.trim().isNotEmpty) {
      final items = await _eval(source, declared, raw, result: raw, src: raw);
      for (final item in items) {
        final title = _first(await _eval(source, rules['chapterName'] ?? '', item,
            src: item));
        final url = _first(await _eval(source, rules['chapterUrl'] ?? '', item,
            src: item));
        if (title.isEmpty) continue;
        chapters.add(
          LegadoChapter(
            title: title,
            url: url,
            isVip: _first(await _eval(source, rules['isVip'] ?? '', item,
                    src: item)) ==
                'true',
            isVolume: _first(await _eval(source, rules['isVolume'] ?? '', item,
                    src: item)) ==
                'true',
            updateTime: _first(await _eval(source, rules['updateTime'] ?? '', item,
                src: item)),
          ),
        );
      }
    }
    return chapters;
  }

  Future<LegadoContent> content(BookSource source, LegadoChapter chapter) async {
    final raw = await _fetch(chapter.url);
    final rule = source.ruleContent['content'] ?? '';
    final values = await _eval(source, rule, raw, result: raw, src: raw);
    return LegadoContent(text: values.join('\n'));
  }

  static String _first(List<String> values) =>
      values.isEmpty ? '' : values.first;

  static String _jsStringLiteral(String value) => _json(value);

  static String _json(Object? value) {
    // Minimal JSON string encoder to avoid importing dart:convert elsewhere.
    final buffer = StringBuffer('"');
    for (final rune in value.toString().runes) {
      switch (rune) {
        case 0x22: buffer.write(r'\"'); break;
        case 0x5c: buffer.write(r'\\'); break;
        case 0x0a: buffer.write(r'\n'); break;
        case 0x0d: buffer.write(r'\r'); break;
        case 0x09: buffer.write(r'\t'); break;
        default:
          if (rune < 0x20) {
            buffer.write(r'\u');
            buffer.write(rune.toRadixString(16).padLeft(4, '0'));
          } else {
            buffer.writeCharCode(rune);
          }
      }
    }
    buffer.write('"');
    return buffer.toString();
  }

  void dispose() {
    runtime.dispose();
    _client?.close();
    _client = null;
  }
}
