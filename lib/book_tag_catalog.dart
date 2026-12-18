/// Runtime-observed tag suggestions shared across discovery filters.
///
/// Preset tags have been removed; suggestions only include tags observed from
/// live search results for the current session.
class BookTagCatalog {
  /// The discovery feeds and local editor share one lightweight in-memory set.
  static final shared = BookTagCatalog();

  final _observed = <String, String>{};

  /// Adds actual result tags without changing a feed's own filtering state.
  void observe(Iterable<String> tags) {
    for (final tag in normalizeBookTags(tags)) {
      _observed.putIfAbsent(bookTagKey(tag), () => tag);
    }
  }

  /// Tags observed from live search results in the current session.
  List<String> get suggestions =>
      normalizeBookTags(_observed.values);
}

final _tagSeparators = RegExp(r'[\s\u3000·,，、;；|/]+');
const _localMarkers = {'轻小说', '本地导入', '本地合订本'};

String _halfWidth(String value) => String.fromCharCodes(
  value.runes.map(
    (rune) => rune >= 0xff01 && rune <= 0xff5e ? rune - 0xfee0 : rune,
  ),
);

/// ASCII case and full-width Latin input do not create duplicate tags.
String bookTagKey(String value) => _halfWidth(value).trim().toLowerCase();

/// Shares Novel.genre's separator contract so a saved tag round-trips exactly.
List<String> normalizeBookTags(Iterable<String> values) {
  final tags = <String, String>{};
  for (final value in values) {
    for (final tag in _halfWidth(value).split(_tagSeparators)) {
      if (tag.isEmpty || _localMarkers.contains(tag)) continue;
      tags.putIfAbsent(bookTagKey(tag), () => tag);
    }
  }
  return List.unmodifiable(tags.values);
}

/// Optional backup fields use this only when present; absence means preserve.
List<String> decodeBookTags(Object? value) {
  if (value is! List ||
      value.length > 100 ||
      value.any((tag) => tag is! String || tag.length > 160)) {
    throw const FormatException('标签格式有误：最多 100 个，每个限 160 字');
  }
  final tags = normalizeBookTags(value.cast<String>());
  if (tags.length > 100) {
    throw const FormatException('每本书最多保存 100 个标签');
  }
  return tags;
}

/// Keeps the local provenance marker separate from user-visible book tags.
String localBookGenre(Iterable<String> tags, {bool series = false}) =>
    [series ? '本地合订本' : '本地导入', ...normalizeBookTags(tags)].join(' ');
