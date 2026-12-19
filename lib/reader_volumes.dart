/// One readable file inside a book. A standalone book has a single volume;
/// a merged series has one per constituent original, in reading order.
class ReaderVolume {
  const ReaderVolume({
    required this.path,
    required this.title,
    required this.chapterOffset,
    required this.chapterCount,
  });

  /// Absolute path of the stored original (EPUB or PDF).
  final String path;

  /// Display title of the volume (the series volume label, or book title).
  final String title;

  /// Index of this volume's first chapter inside the combined chapter list
  /// of the book that owns progress and bookmarks.
  final int chapterOffset;

  /// Number of chapters contributed by this volume.
  final int chapterCount;
}
