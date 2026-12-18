/// 占位：本地目录扫描入口。原实现原生层 MethodChannel + Dart 过滤。
/// 单机版 Dart 层已在 local_import_batch / book_documents 里完成主链路，此文件只提供符号对齐。
library;

import 'package:path/path.dart' as p;

/// 给定目录路径，返回该目录下所有合法文本/epub 文件。
Future<List<LocalScannedFile>> scanLocalDirectory(String directoryPath) async {
  return []; // 真正的扫描走 MethodChannel，这里只是 stub 占位
}

class LocalScannedFile {
  const LocalScannedFile({required this.name, required this.path});
  final String name, path;
}
