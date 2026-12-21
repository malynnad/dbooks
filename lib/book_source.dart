import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// A Legado-compatible book source.
///
/// Field names mirror 阅读3's export JSON so a source copied out of Legado
/// can be imported verbatim. Rules are kept as raw strings: interpretation
/// lives in `book_source_rule.dart` so models stay dependency-free.
class BookSource {
  const BookSource({
    required this.url,
    required this.name,
    this.group = '',
    this.type = BookSourceType.text,
    this.comment = '',
    this.enabled = true,
    this.cookieJar = false,
    this.httpTimeout = 15000,
    this.loginUrl = '',
    this.concurrentRate = '',
    this.searchUrl = '',
    this.jsLib = '',
    this.ruleSearch = const <String, String>{},
    this.ruleBookInfo = const <String, String>{},
    this.ruleToc = const <String, String>{},
    this.ruleContent = const <String, String>{},
    this.ruleExplore = const <String, String>{},
  });

  final String url;
  final String name;
  final String group;
  final BookSourceType type;
  final String comment;
  final bool enabled;
  final bool cookieJar;
  final int httpTimeout;
  final String loginUrl;
  final String concurrentRate;
  final String searchUrl;
  /// Shared JavaScript function library (GetUL, Sort, decryptChapter, ...).
  final String jsLib;
  final Map<String, String> ruleSearch;
  final Map<String, String> ruleBookInfo;
  final Map<String, String> ruleToc;
  final Map<String, String> ruleContent;
  final Map<String, String> ruleExplore;

  /// Legado uses `bookSourceUrl` as the stable identity of a source.
  String get id => url;

  bool get supportsSearch => searchUrl.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
    'bookSourceUrl': url,
    'bookSourceName': name,
    'bookSourceGroup': group,
    'bookSourceType': type.value,
    'bookSourceComment': comment,
    'enabled': enabled,
    'enabledCookieJar': cookieJar,
    'httpTimeOut': httpTimeout,
    'loginUrl': loginUrl,
    'concurrentRate': concurrentRate,
    'searchUrl': searchUrl,
    'jsLib': jsLib,
    'ruleSearch': ruleSearch,
    'ruleBookInfo': ruleBookInfo,
    'ruleToc': ruleToc,
    'ruleContent': ruleContent,
    'ruleExplore': ruleExplore,
  };

  BookSource copyWith({
    String? url,
    String? name,
    String? group,
    BookSourceType? type,
    String? comment,
    bool? enabled,
    bool? cookieJar,
    int? httpTimeout,
    String? loginUrl,
    String? concurrentRate,
    String? searchUrl,
    String? jsLib,
    Map<String, String>? ruleSearch,
    Map<String, String>? ruleBookInfo,
    Map<String, String>? ruleToc,
    Map<String, String>? ruleContent,
    Map<String, String>? ruleExplore,
  }) => BookSource(
    url: url ?? this.url,
    name: name ?? this.name,
    group: group ?? this.group,
    type: type ?? this.type,
    comment: comment ?? this.comment,
    enabled: enabled ?? this.enabled,
    cookieJar: cookieJar ?? this.cookieJar,
    httpTimeout: httpTimeout ?? this.httpTimeout,
    loginUrl: loginUrl ?? this.loginUrl,
    concurrentRate: concurrentRate ?? this.concurrentRate,
    searchUrl: searchUrl ?? this.searchUrl,
    jsLib: jsLib ?? this.jsLib,
    ruleSearch: ruleSearch ?? this.ruleSearch,
    ruleBookInfo: ruleBookInfo ?? this.ruleBookInfo,
    ruleToc: ruleToc ?? this.ruleToc,
    ruleContent: ruleContent ?? this.ruleContent,
    ruleExplore: ruleExplore ?? this.ruleExplore,
  );

  static BookSource? fromJson(Object? value) {
    if (value is! Map) return null;
    // Legado exports use `bookSource*` keys; some source-repository lists
    // (e.g. 源仓库 exports) use the shorter `source*` keys instead.
    final url = _cleanUrl(_pick(value, const ['bookSourceUrl', 'sourceUrl', 'url']));
    if (url.isEmpty) return null;
    return BookSource(
      url: url,
      name: _text(_pick(value, const ['bookSourceName', 'sourceName', 'name']))
          .ifEmpty(url),
      group: _text(_pick(value, const ['bookSourceGroup', 'sourceGroup', 'group'])),
      type: BookSourceType.fromValue(
        _pick(value, const ['bookSourceType', 'sourceType', 'type']),
      ),
      comment: _text(
        _pick(value, const ['bookSourceComment', 'sourceComment', 'comment']),
      ),
      enabled: _bool(
        _pick(value, const ['enabled', 'sourceEnabled']),
        fallback: true,
      ),
      cookieJar: _bool(value['enabledCookieJar']),
      httpTimeout: _int(value['httpTimeOut'], fallback: 15000),
      loginUrl: _text(value['loginUrl']),
      concurrentRate: _text(value['concurrentRate']),
      searchUrl: _cleanUrl(_pick(value, const ['searchUrl', 'search_url'])),
      jsLib: _text(_pick(value, const ['jsLib', 'js_lib'])),
      ruleSearch: _rules(value['ruleSearch']),
      ruleBookInfo: _rules(value['ruleBookInfo']),
      ruleToc: _rules(value['ruleToc']),
      ruleContent: _rules(value['ruleContent']),
      ruleExplore: _rules(value['ruleExplore']),
    );
  }

  /// First non-null key from [keys], mimicking Legado's tolerant imports.
  static Object? _pick(Map map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value != null) return value;
    }
    return null;
  }

  /// Repository exports sometimes double-escape slashes (`http:\/\/x.com`).
  static String _cleanUrl(Object? value) {
    final text = _text(value);
    if (text.isEmpty) return '';
    return text.replaceAll(r'\/', '/');
  }

  static String _text(Object? value) =>
      value == null ? '' : value.toString().trim();

  static bool _bool(Object? value, {bool fallback = false}) => switch (value) {
    true => true,
    false => false,
    'true' => true,
    'false' => false,
    1 => true,
    0 => false,
    _ => fallback,
  };

  static int _int(Object? value, {required int fallback}) =>
      switch (value) {
        final int number => number,
        final double number => number.round(),
        final String text => int.tryParse(text) ?? fallback,
        _ => fallback,
      };

  static Map<String, String> _rules(Object? value) {
    if (value is! Map) return const <String, String>{};
    return {
      for (final entry in value.entries)
        if (entry.key is String && entry.value != null)
          entry.key as String: entry.value.toString(),
    };
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

enum BookSourceType {
  text(0),
  audio(1),
  image(2);

  const BookSourceType(this.value);
  final int value;

  static BookSourceType fromValue(Object? value) => switch (value) {
    1 => BookSourceType.audio,
    2 => BookSourceType.image,
    '1' => BookSourceType.audio,
    '2' => BookSourceType.image,
    _ => BookSourceType.text,
  };

  String get label => switch (this) {
    BookSourceType.text => '文字',
    BookSourceType.audio => '听书',
    BookSourceType.image => '漫画',
  };
}

/// Result of importing a batch of Legado sources.
class BookSourceImportResult {
  const BookSourceImportResult({required this.sources, required this.errors});
  final List<BookSource> sources;
  final List<String> errors;

  bool get isEmpty => sources.isEmpty && errors.isEmpty;
}

/// Parses Legado's exported JSON (a single object, an array, or a
/// newline-delimited list of objects/arrays) into [BookSource] values.
class BookSourceParser {
  const BookSourceParser._();

  static BookSourceImportResult parse(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return const BookSourceImportResult(
        sources: <BookSource>[],
        errors: <String>['内容为空'],
      );
    }
    final candidates = <Object?>[];
    try {
      _collect(jsonDecode(trimmed), candidates);
    } on FormatException {
      // Legado sometimes exports one JSON object per line.
      var parsedAny = false;
      for (final line in trimmed.split(RegExp(r'\r?\n'))) {
        if (line.trim().isEmpty) continue;
        try {
          _collect(jsonDecode(line), candidates);
          parsedAny = true;
        } on FormatException {
          // Keep the line as a reported error below.
        }
      }
      if (!parsedAny) {
        return BookSourceImportResult(
          sources: const <BookSource>[],
          errors: <String>['不是有效的书源 JSON'],
        );
      }
    }

    final sources = <BookSource>[];
    final errors = <String>[];
    for (final candidate in candidates) {
      final source = BookSource.fromJson(candidate);
      if (source != null) {
        sources.add(source);
      } else {
        errors.add('跳过一条缺少 bookSourceUrl 的记录');
      }
    }
    return BookSourceImportResult(sources: sources, errors: errors);
  }

  static void _collect(Object? value, List<Object?> out) {
    if (value is List) {
      for (final item in value) {
        _collect(item, out);
      }
    } else if (value is Map) {
      // Accept an envelope object that wraps the actual list.
      final wrapped = value['sources'] ?? value['bookSources'];
      if (wrapped is List) {
        _collect(wrapped, out);
      } else {
        out.add(value);
      }
    }
  }
}

/// Persists book sources in SharedPreferences as a single JSON array.
///
/// Kept independent of [LibraryState] so an experimental source list never
/// changes the shape of the reading backup.
class BookSourceStore {
  BookSourceStore(this._preferences);

  static const preferenceKey = 'dbook.book_sources.v1';
  static const maxSources = 5000;
  static const maxStoredBytes = 8 * 1024 * 1024;

  static BookSourceStore? _shared;

  /// Process-wide store, loaded once on first access. The UI opens a single
  /// instance so toggles and imports are visible everywhere.
  static Future<BookSourceStore> shared() async =>
      _shared ??= await load();

  final SharedPreferences _preferences;
  final List<BookSource> _sources = <BookSource>[];
  final Set<String> _disabled = <String>{};

  List<BookSource> get sources => List.unmodifiable(_sources);
  int get length => _sources.length;
  int get enabledCount => _sources.where((source) => source.enabled).length;
  bool get isEmpty => _sources.isEmpty;
  bool get isNotEmpty => _sources.isNotEmpty;

  static Future<BookSourceStore> load() async =>
      BookSourceStore(await SharedPreferences.getInstance())
        .._read();

  void _read() {
    final raw = _preferences.getString(preferenceKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final restored = <BookSource>[];
      for (final item in decoded.take(maxSources)) {
        final source = BookSource.fromJson(item);
        if (source == null) continue;
        restored.add(source.enabled ? source : source.copyWith(enabled: false));
      }
      _sources
        ..clear()
        ..addAll(restored);
    } on FormatException {
      // Do not destroy a partially corrupt store on startup; wait for an
      // explicit user action to overwrite it.
    }
  }

  Future<void> _write() async {
    final encoded = jsonEncode(_sources.map((source) => source.toJson()).toList());
    if (utf8.encode(encoded).length > maxStoredBytes) {
      throw const FormatException('书源数据过大，无法保存（上限 8 MiB）');
    }
    await _preferences.setString(preferenceKey, encoded);
  }

  BookSource? find(String url) {
    for (final source in _sources) {
      if (source.url == url) return source;
    }
    return null;
  }

  /// Merges by [BookSource.url]. Existing sources keep their position; their
  /// rules are replaced so re-importing an updated subscription refreshes them.
  Future<int> merge(Iterable<BookSource> incoming) async {
    final byUrl = {for (final source in _sources) source.url: source};
    var added = 0;
    for (final source in incoming) {
      if (byUrl.containsKey(source.url)) {
        byUrl[source.url] = source;
      } else {
        byUrl[source.url] = source;
        added++;
      }
    }
    if (byUrl.length > maxSources) {
      throw FormatException('书源数量超过 $maxSources，请精简后再导入');
    }
    final order = [for (final source in _sources) source.url];
    for (final url in byUrl.keys) {
      if (!order.contains(url)) order.add(url);
    }
    _sources
      ..clear()
      ..addAll([for (final url in order) byUrl[url]!]);
    await _write();
    return added;
  }

  Future<void> remove(String url) async {
    _sources.removeWhere((source) => source.url == url);
    _disabled.remove(url);
    await _write();
  }

  Future<void> clear() async {
    _sources.clear();
    _disabled.clear();
    await _preferences.remove(preferenceKey);
  }

  Future<void> setEnabled(String url, bool enabled) async {
    final index = _sources.indexWhere((source) => source.url == url);
    if (index < 0) return;
    final source = _sources[index];
    if (source.enabled == enabled) return;
    _sources[index] = source.copyWith(enabled: enabled);
    if (enabled) {
      _disabled.remove(url);
    } else {
      _disabled.add(url);
    }
    await _write();
  }

  Future<void> replace(BookSource source) async {
    final index = _sources.indexWhere((item) => item.url == source.url);
    if (index < 0) return;
    _sources[index] = source;
    await _write();
  }

  List<BookSource> search(String query) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return sources;
    return _sources
        .where(
          (source) =>
              source.name.toLowerCase().contains(needle) ||
              source.group.toLowerCase().contains(needle) ||
              source.url.toLowerCase().contains(needle),
        )
        .toList(growable: false);
  }
}
