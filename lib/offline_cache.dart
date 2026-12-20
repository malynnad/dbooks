import 'package:flutter/foundation.dart';

import 'catalog.dart';
import 'ui_notifiers.dart';

/// Cache generation token. Writes and removals invalidate earlier tokens.
typedef CacheEpoch = ({int all, int book});

/// Metadata for one offline book. The Windows build has no online sources, so
/// these entries live only in memory and never touch the file system.
class OfflineBook {
  OfflineBook({
    required this.novel,
    required this.chapterBytes,
    this.illustrationBytes = const {},
  }) : chapterIds = Set.unmodifiable(
         novel.chapters.map((chapter) => chapter.id),
       ),
       cachedCount = novel.chapters
           .where((chapter) => chapterBytes.containsKey(chapter.id))
           .length,
       bytes =
           chapterBytes.values.fold(0, (a, b) => a + b) +
           illustrationBytes.values.fold(0, (a, b) => a + b);

  OfflineBook._({
    required this.novel,
    required this.chapterBytes,
    required this.illustrationBytes,
    required this.chapterIds,
    required this.cachedCount,
    required this.bytes,
  });

  final Novel novel;
  final Map<int, int> chapterBytes;
  final Map<String, int> illustrationBytes;
  final Set<int> chapterIds;
  final int cachedCount;
  final int bytes;

  OfflineBook _withChapter(int id, int size) => OfflineBook._(
    novel: novel,
    chapterBytes: Map.unmodifiable({...chapterBytes, id: size}),
    illustrationBytes: illustrationBytes,
    chapterIds: chapterIds,
    cachedCount: cachedCount + (chapterBytes.containsKey(id) ? 0 : 1),
    bytes: bytes - (chapterBytes[id] ?? 0) + size,
  );

  OfflineBook _withIllustration(String url, int size) => OfflineBook._(
    novel: novel,
    chapterBytes: chapterBytes,
    illustrationBytes: Map.unmodifiable({...illustrationBytes, url: size}),
    chapterIds: chapterIds,
    cachedCount: cachedCount,
    bytes: bytes - (illustrationBytes[url] ?? 0) + size,
  );
}

/// In-memory stand-in for the upstream offline chapter/illustration cache.
///
/// dbooks only reads local books and has no online book sources. The class
/// keeps the public API used by the repository and reader widgets, but writes
/// nothing to disk: no cache directory is created, ever.
class OfflineCacheStore extends ChangeNotifier {
  OfflineCacheStore();

  static const maxBodyBytes = 8 * 1024 * 1024;
  static const maxIllustrationBytes = 8 * 1024 * 1024;

  static Future<OfflineCacheStore> forApp() async => OfflineCacheStore();

  final Map<int, OfflineBook> _books = {};
  final Map<String, Set<int>> _illustrationOwners = {};
  final Map<int, int> _bookEpochs = {};
  final Map<int, FrameChangeNotifier> _bookChanges = {};
  int _allEpoch = 0;
  bool _loaded = false;
  bool _disposed = false;

  bool get loaded => _loaded;
  List<OfflineBook> get books => List.unmodifiable(_books.values);
  OfflineBook? book(int id) => _books[id];
  Listenable bookChanges(int id) =>
      _bookChanges.putIfAbsent(id, FrameChangeNotifier.new);
  int get bytes => _books.values.fold(0, (total, book) => total + book.bytes);

  CacheEpoch epochFor(int id) => (all: _allEpoch, book: _bookEpochs[id] ?? 0);
  bool isCurrent(int id, CacheEpoch epoch) => epochFor(id) == epoch;

  Future<void> load() async {
    _loaded = true;
  }

  Future<Novel?> readBook(int id) async => _books[id]?.novel;

  Future<String?> readChapter(int id, int cid) async => null;

  Future<bool> hasIllustration(int id, String url) async =>
      _books[id]?.illustrationBytes.containsKey(url) ?? false;

  Future<Uint8List?> readIllustration(String url) async => null;

  Future<bool> saveBook(Novel novel, {required CacheEpoch epoch}) async {
    if (!isCurrent(novel.id, epoch)) return false;
    final previous = _books[novel.id];
    final stored = novel.chapters.isEmpty && previous != null
        ? novel.withChapters(previous.novel.chapters)
        : novel;
    final ids = <int>{};
    if (stored.chapters.any((c) => c.id <= 0 || !ids.add(c.id))) {
      throw const FormatException('目录缺少唯一的稳定章节标识');
    }
    _books[novel.id] = OfflineBook(
      novel: stored,
      chapterBytes: previous?.chapterBytes ?? const {},
      illustrationBytes: previous?.illustrationBytes ?? const {},
    );
    _changed(novel.id);
    return true;
  }

  Future<bool> saveChapter(
    int id,
    int cid,
    String text, {
    required CacheEpoch epoch,
  }) async {
    if (text.trim().isEmpty) throw const FormatException('章节正文为空');
    final size = text.length;
    if (size > maxBodyBytes) {
      throw const FormatException('章节超过本地缓存大小限制');
    }
    if (!isCurrent(id, epoch)) return false;
    final previous = _books[id];
    if (previous == null || !previous.chapterIds.contains(cid)) return false;
    _books[id] = previous._withChapter(cid, size);
    _changed(id);
    return true;
  }

  Future<bool> saveIllustration(
    int id,
    String url,
    Uint8List bytes, {
    required CacheEpoch epoch,
  }) async {
    if (bytes.isEmpty || bytes.length > maxIllustrationBytes) {
      throw const FormatException('插图超过本地缓存大小限制');
    }
    if (!isCurrent(id, epoch)) return false;
    final previous = _books[id];
    if (previous == null) return false;
    _books[id] = previous._withIllustration(url, bytes.length);
    (_illustrationOwners[url] ??= {}).add(id);
    _changed(id);
    return true;
  }

  Future<void> removeBook(int id) async {
    _bookEpochs[id] = (_bookEpochs[id] ?? 0) + 1;
    _books.remove(id);
    _illustrationOwners.removeWhere((_, owners) {
      owners.remove(id);
      return owners.isEmpty;
    });
    _changed(id);
  }

  Future<void> clear() async {
    _allEpoch++;
    _books.clear();
    _illustrationOwners.clear();
    _changed();
  }

  void _changed([int? id]) {
    if (_disposed) return;
    if (id == null) {
      for (final observer in _bookChanges.values) {
        observer.notifyListeners();
      }
    } else {
      _bookChanges[id]?.notifyListeners();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final observer in _bookChanges.values) {
      observer.dispose();
    }
    super.dispose();
  }
}

String formatCacheBytes(int bytes) => bytes >= 1024 * 1024 * 1024
    ? '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB'
    : bytes >= 1024 * 1024
    ? '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB'
    : '${(bytes / 1024).ceil()} KB';
