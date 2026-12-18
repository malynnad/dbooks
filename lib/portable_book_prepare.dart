/// 简化的便携格式预处理器。
/// 原始实现会把 EPUB/MOBI/ZIP 等非 TXT 转成可读文本；单机版只保留 TXT / EPUB，
/// 其它格式一律返回错误，调用链不会崩溃。
import 'dart:io';

typedef PreparedBookDocument = ({String name, String? path, String? error});

class PortableBookPreparer {
  PortableBookPreparer({
    required this.directory,
    required this.textCodecToken,
    required this.decodeNames,
    required this.convert,
    required this.extractKindle,
    this.extractPdf,
  });

  final Directory directory;
  final Object textCodecToken;
  final Future<List<String>> Function(List<String> names) decodeNames;
  final Future<List<PreparedBookDocument>> Function(String name, String path) convert;
  final Future<int> Function(String source, String output) extractKindle;
  final Future<void> Function(String name, String source, String output)? extractPdf;

  Future<List<PreparedBookDocument>> prepare(String name, String path) async {
    final lower = name.toLowerCase();
    if (lower.endsWith('.pdf')) {
      return [
        (name: name, path: null, error: '当前构建暂不支持 PDF，请转换为 EPUB 或 TXT 后导入'),
      ];
    }
    if (RegExp(r'\.(txt|epub|mobi|azw|azw3|prc)$').hasMatch(lower)) {
      return [(name: name, path: path, error: null)];
    }
    return [
      (
        name: name,
        path: null,
        error: '当前构建支持 TXT、EPUB、MOBI、AZW、AZW3、PRC 格式',
      ),
    ];
  }

  Future<void> releasePaths(Iterable<String?> paths) async {}

  static Future<void> clearPreviousRuns(Directory directory) async {
    if (await directory.exists()) await directory.delete(recursive: true);
    await directory.create(recursive: true);
  }
}
