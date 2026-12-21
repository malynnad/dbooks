import 'dart:convert';

import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' show parseFragment;
import 'package:xml/xml.dart' as xml;
import 'package:xml/xpath.dart';

/// How a single rule segment is interpreted.
enum BookRuleKind {
  css,
  xpath,
  jsonPath,
  regex,
  javaScript,
  literal,
}

/// One parsed rule segment, e.g. `@Css:div.title@text` or `$.books[*].name`.
class BookRuleExpression {
  const BookRuleExpression({
    required this.kind,
    required this.source,
    this.attribute,
  });

  final BookRuleKind kind;
  final String source;
  final String? attribute;

  @override
  String toString() => 'BookRuleExpression($kind, $source, $attribute)';
}

/// The outcome of evaluating a rule, including why it produced no values.
class BookRuleResult {
  const BookRuleResult._({
    required this.values,
    required this.unsupported,
    required this.error,
  });

  final List<String> values;
  final bool unsupported;
  final String? error;

  bool get isEmpty => values.isEmpty;

  factory BookRuleResult.values(List<String> values) =>
      BookRuleResult._(
        values: values,
        unsupported: false,
        error: null,
      );

  factory BookRuleResult.empty({String? error, bool unsupported = false}) =>
      BookRuleResult._(
        values: const <String>[],
        unsupported: unsupported,
        error: error,
      );
}

/// A lightweight Legado-compatible rule engine.
///
/// Supported syntax:
///  * `@Css:selector@attr` — CSS selector plus optional attribute/text access
///  * `@XPath:...` — XPath over the (normalised) document
///  * `@Json:$.a.b[*].c` — a practical JSONPath subset
///  * `/regex/` or a bare expression — regular expression, first group wins
///  * `segment##segment` — feed results into the next segment
///  * `segment||segment` — first segment that yields a value wins
///  * `{{name}}` — substitute a named variable collected earlier
///
/// `@js:` rules and `{{...}}` script blocks are deliberately reported as
/// [unsupported] instead of silently failing; phase 4 plugs in a WebView2
/// evaluator through [scriptEvaluator].
class BookRuleEngine {
  BookRuleEngine({this.scriptEvaluator, this.variables = const <String, String>{}});

  /// Optional bridge for JavaScript rules. Receives the script and the
  /// current content; returns the extracted values.
  final Future<List<String>> Function(String script, String content)?
  scriptEvaluator;
  final Map<String, String> variables;

  static const cssAttributes = <String>{
    'text',
    'textNodes',
    'html',
    'outerHtml',
    'all',
  };

  /// Parse one rule expression without evaluating it.
  static BookRuleExpression parse(String raw) {
    var source = raw.trim();
    var kind = BookRuleKind.css;

    final prefix = _matchPrefix(source);
    if (prefix != null) {
      kind = prefix.$1;
      source = prefix.$2.trim();
    } else if (source.startsWith(r'{{') && source.endsWith('}}')) {
      kind = BookRuleKind.javaScript;
      source = source.substring(2, source.length - 2).trim();
    } else if (source.startsWith('\$') || _looksLikeJsonPath(source)) {
      kind = BookRuleKind.jsonPath;
    } else if (source.startsWith('/') &&
        source.length > 2 &&
        source.lastIndexOf('/') == source.length - 1) {
      kind = BookRuleKind.regex;
    } else if (source.startsWith('//')) {
      kind = BookRuleKind.xpath;
    } else if (_isLiteral(source)) {
      kind = BookRuleKind.literal;
    }

    String? attribute;
    if (kind == BookRuleKind.css) {
      final split = _splitAttribute(source);
      source = split.$1;
      attribute = split.$2;
    }

    return BookRuleExpression(
      kind: kind,
      source: source,
      attribute: attribute,
    );
  }

  static (BookRuleKind, String)? _matchPrefix(String source) {
    const prefixes = <String, BookRuleKind>{
      '@css:': BookRuleKind.css,
      '@xpath:': BookRuleKind.xpath,
      '@json:': BookRuleKind.jsonPath,
      '@jsonpath:': BookRuleKind.jsonPath,
      '@regex:': BookRuleKind.regex,
      '@js:': BookRuleKind.javaScript,
      '@javascript:': BookRuleKind.javaScript,
    };
    final lower = source.toLowerCase();
    for (final entry in prefixes.entries) {
      if (lower.startsWith(entry.key)) {
        return (entry.value, source.substring(entry.key.length));
      }
    }
    return null;
  }

  static   bool _looksLikeJsonPath(String source) =>
      source.startsWith('\$.') ||
      source.startsWith('\$[') ||
      (source.startsWith('data.') && source.contains('['));

  static bool _isLiteral(String source) =>
      source.startsWith('@@') || source.startsWith('##');

  static (String, String?) _splitAttribute(String source) {
    final at = source.lastIndexOf('@');
    if (at <= 0) return (source, null);
    final name = source.substring(at + 1).trim();
    if (name.isEmpty) return (source, null);
    // Known text/structure accessors plus real HTML attributes (href, src,
    // data-src, title, content ...). A bare CSS pseudo-class never starts
    // with '@', so this is safe for ordinary selectors.
    if (cssAttributes.contains(name) ||
        RegExp(r'^[a-zA-Z_:][-a-zA-Z0-9_:.]*$').hasMatch(name)) {
      return (source.substring(0, at).trim(), name);
    }
    return (source, null);
  }

  /// Evaluate [rule] against [content].
  Future<BookRuleResult> evaluate(
    String rule,
    String content, {
    Map<String, String>? variables,
  }) async {
    final scope = <String, String>{
      ...this.variables,
      ...?variables,
    };
    final substituted = _substitute(rule, scope);
    return _evaluateExpression(substituted, content, scope);
  }

  Future<BookRuleResult> _evaluateExpression(
    String rule,
    String content,
    Map<String, String> scope,
  ) async {
    // Alternatives: the first one that yields values wins.
    for (final alternative in splitTopLevel(rule, '||')) {
      final chained = splitTopLevel(alternative, '##');
      var current = content;
      var last = BookRuleResult.empty();
      var anyUnsupported = false;
      String? lastError;
      var failed = false;
      for (final segment in chained) {
        if (segment.trim().isEmpty) continue;
        last = await _evaluateSegment(segment, current, scope);
        if (last.unsupported) anyUnsupported = true;
        if (last.error != null) lastError = last.error;
        if (last.isEmpty) {
          failed = true;
          break;
        }
        current = last.values.join('\n');
      }
      if (!failed && last.values.isNotEmpty) return last;
      if (anyUnsupported) {
        return BookRuleResult.empty(unsupported: true, error: lastError);
      }
      if (lastError != null) {
        return BookRuleResult.empty(error: lastError);
      }
    }
    return BookRuleResult.empty();
  }

  Future<BookRuleResult> _evaluateSegment(
    String raw,
    String content,
    Map<String, String> scope,
  ) async {
    final expression = parse(raw);
    switch (expression.kind) {
      case BookRuleKind.css:
        return _css(expression, content);
      case BookRuleKind.xpath:
        return _xpath(expression, content);
      case BookRuleKind.jsonPath:
        return _jsonPath(expression, content);
      case BookRuleKind.regex:
        return _regex(expression, content);
      case BookRuleKind.literal:
        return BookRuleResult.values(<String>[expression.source.replaceFirst('@@', '')]);
      case BookRuleKind.javaScript:
        if (scriptEvaluator == null) {
          return BookRuleResult.empty(
            unsupported: true,
            error: 'JavaScript 规则需要脚本执行器（阶段 4）',
          );
        }
        try {
          final values = await scriptEvaluator!(expression.source, content);
          return BookRuleResult.values(values);
        } catch (error) {
          return BookRuleResult.empty(error: error.toString());
        }
    }
  }

  BookRuleResult _css(BookRuleExpression expression, String content) {
    if (content.trim().isEmpty) return BookRuleResult.empty();
    final document = parseFragment(content);
    final selector = expression.source.trim();
    if (selector.isEmpty) return BookRuleResult.empty();
    List<html_dom.Element> nodes;
    try {
      nodes = document.querySelectorAll(selector);
    } catch (error) {
      return BookRuleResult.empty(error: 'CSS 选择器无效: $error');
    }
    final attribute = expression.attribute;
    final values = <String>[];
    for (final node in nodes) {
      final value = switch (attribute) {
        // No attribute follows Legado's convention: return the node's HTML so
        // a chained rule (e.g. `h3@text`) can parse within each item.
        null || 'outerHtml' || 'all' => node.outerHtml,
        'text' || 'textNodes' => node.text,
        'html' => node.innerHtml,
        final name => node.attributes[name],
      };
      final text = value?.trim() ?? '';
      if (text.isNotEmpty) values.add(text);
    }
    return BookRuleResult.values(values);
  }

  BookRuleResult _xpath(BookRuleExpression expression, String content) {
    if (content.trim().isEmpty || expression.source.isEmpty) {
      return BookRuleResult.empty();
    }
    // Normalise HTML into XML-shaped markup so tags are balanced.
    final normalised = parseFragment(content).outerHtml;
    xml.XmlDocument document;
    try {
      document = xml.XmlDocument.parse(normalised);
    } on xml.XmlParserException {
      try {
        document = xml.XmlDocument.parse(content);
      } on xml.XmlParserException catch (error) {
        return BookRuleResult.empty(error: 'XPath 文档解析失败: ${error.message}');
      }
    }
    Iterable<xml.XmlNode> nodes;
    try {
      nodes = document.xpath(expression.source);
    } catch (error) {
      return BookRuleResult.empty(error: 'XPath 表达式无效: $error');
    }
    final values = <String>[];
    for (final node in nodes) {
      final value = switch (node) {
        xml.XmlAttribute() => node.value,
        xml.XmlText() => node.value,
        xml.XmlElement() => node.innerText,
        _ => node.toString(),
      };
      final text = value.trim();
      if (text.isNotEmpty) values.add(text);
    }
    return BookRuleResult.values(values);
  }

  BookRuleResult _jsonPath(BookRuleExpression expression, String content) {
    Object? root;
    try {
      root = jsonDecode(content);
    } on FormatException {
      return BookRuleResult.empty(error: 'JSON 内容解析失败');
    }
    final steps = _parseJsonPath(expression.source);
    if (steps == null) {
      return BookRuleResult.empty(error: 'JSONPath 表达式无效: ${expression.source}');
    }
    var current = <Object?>[root];
    for (final step in steps) {
      final next = <Object?>[];
      for (final value in current) {
        next.addAll(_applyJsonStep(value, step));
      }
      current = next;
      if (current.isEmpty) break;
    }
    final values = <String>[
      for (final value in current)
        switch (value) {
          null => '',
          final String text => text.trim(),
          final num number => number.toString(),
          final bool flag => flag.toString(),
          _ => jsonEncode(value),
        },
    ]..removeWhere((value) => value.isEmpty);
    return BookRuleResult.values(values);
  }

  BookRuleResult _regex(BookRuleExpression expression, String content) {
    var pattern = expression.source;
    if (pattern.length >= 2 && pattern.startsWith('/')) {
      final last = pattern.lastIndexOf('/');
      pattern = pattern.substring(1, last);
    }
    if (pattern.isEmpty) return BookRuleResult.empty();
    RegExp regex;
    try {
      regex = RegExp(pattern, multiLine: true, dotAll: true);
    } catch (error) {
      return BookRuleResult.empty(error: '正则表达式无效: $error');
    }
    final values = <String>[];
    for (final match in regex.allMatches(content)) {
      final value = (match.groupCount >= 1 ? match.group(1) : match.group(0))
          ?.trim();
      if (value != null && value.isNotEmpty) values.add(value);
    }
    return BookRuleResult.values(values);
  }

  static String _substitute(String rule, Map<String, String> variables) =>
      rule.replaceAllMapped(
        RegExp(r'\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}'),
        (match) => variables[match.group(1)] ?? match.group(0) ?? '',
      );

  /// Split on a separator that appears outside quotes, brackets and JS blocks.
  static List<String> splitTopLevel(String source, String separator) {
    final parts = <String>[];
    final buffer = StringBuffer();
    var depth = 0;
    var quote = '';
    var escaped = false;
    for (var i = 0; i < source.length; i++) {
      final char = source[i];
      if (escaped) {
        buffer.write(char);
        escaped = false;
        continue;
      }
      if (char == r'\') {
        buffer.write(char);
        escaped = true;
        continue;
      }
      if (quote.isNotEmpty) {
        buffer.write(char);
        if (char == quote) quote = '';
        continue;
      }
      if (char == "'" || char == '"') {
        quote = char;
        buffer.write(char);
        continue;
      }
      if (char == '(' || char == '[' || char == '{') {
        depth++;
        buffer.write(char);
        continue;
      }
      if (char == ')' || char == ']' || char == '}') {
        if (depth > 0) depth--;
        buffer.write(char);
        continue;
      }
      if (depth == 0 &&
          source.startsWith(separator, i) &&
          (separator.length == 1 ||
              i + separator.length <= source.length)) {
        parts.add(buffer.toString());
        buffer.clear();
        i += separator.length - 1;
        continue;
      }
      buffer.write(char);
    }
    parts.add(buffer.toString());
    return parts;
  }
}

/// JSONPath step used by the engine's compact evaluator.
sealed class _JsonStep {
  const _JsonStep();
}

class _JsonProperty extends _JsonStep {
  const _JsonProperty(this.name);
  final String name;
}

class _JsonIndex extends _JsonStep {
  const _JsonIndex(this.index);
  final int index;
}

class _JsonWildcard extends _JsonStep {
  const _JsonWildcard();
}

class _JsonRecursive extends _JsonStep {
  const _JsonRecursive(this.name);
  final String name;
}

List<_JsonStep>? _parseJsonPath(String expression) {
  var source = expression.trim();
  if (source.isEmpty) return null;
  if (source.startsWith('\$')) source = source.substring(1);
  final steps = <_JsonStep>[];
  var i = 0;
  while (i < source.length) {
    final char = source[i];
    if (char == '.') {
      if (i + 1 < source.length && source[i + 1] == '.') {
        i += 2;
        final name = _readName(source, i);
        if (name.$1.isEmpty) return null;
        steps.add(_JsonRecursive(name.$1));
        i = name.$2;
      } else {
        i++;
        final name = _readName(source, i);
        if (name.$1.isEmpty) return null;
        steps.add(_JsonProperty(name.$1));
        i = name.$2;
      }
    } else if (char == '[') {
      final end = source.indexOf(']', i + 1);
      if (end < 0) return null;
      final inner = source.substring(i + 1, end).trim();
      if (inner == '*') {
        steps.add(const _JsonWildcard());
      } else if (inner.startsWith('"') || inner.startsWith("'")) {
        final quote = inner[0];
        if (inner.length < 2 || inner.lastIndexOf(quote) != inner.length - 1) {
          return null;
        }
        steps.add(_JsonProperty(inner.substring(1, inner.length - 1)));
      } else {
        final index = int.tryParse(inner);
        if (index == null) return null;
        steps.add(_JsonIndex(index));
      }
      i = end + 1;
    } else {
      return null;
    }
  }
  return steps;
}

(String, int) _readName(String source, int start) {
  final buffer = StringBuffer();
  var i = start;
  while (i < source.length) {
    final char = source[i];
    if (char == '.' || char == '[') break;
    buffer.write(char);
    i++;
  }
  return (buffer.toString(), i);
}

List<Object?> _applyJsonStep(Object? value, _JsonStep step) => switch (step) {
  _JsonProperty(:final name) => switch (value) {
    final Map map => <Object?>[map[name]],
    _ => const <Object?>[],
  },
  _JsonIndex(:final index) => switch (value) {
    final List list when index >= 0 && index < list.length => <Object?>[list[index]],
    _ => const <Object?>[],
  },
  _JsonWildcard() => switch (value) {
    final List list => List<Object?>.from(list),
    final Map map => map.values.toList(growable: false),
    _ => const <Object?>[],
  },
  _JsonRecursive(:final name) => _jsonRecursive(value, name),
};

List<Object?> _jsonRecursive(Object? value, String name) {
  final found = <Object?>[];
  void visit(Object? node) {
    if (node is Map) {
      for (final entry in node.entries) {
        if (entry.key == name) found.add(entry.value);
        visit(entry.value);
      }
    } else if (node is List) {
      for (final item in node) {
        visit(item);
      }
    }
  }

  visit(value);
  return found;
}
