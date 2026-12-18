/// 简化的本地导入批次报告与辅助类型。
import 'dart:async';

import 'book_documents.dart';
import 'catalog.dart';
import 'local_books.dart';

/// notices 字段与调用方的 record 形式对齐。
typedef LocalImportNotice = ({String name, String message});

class LocalImportReport {
  const LocalImportReport({
    required this.bookIds,
    required this.added,
    required this.existing,
    this.failures = const [],
    this.notices = const [],
  });
  final List<int> bookIds;
  final int added, existing;
  final List<({String name, String message})> failures;
  final List<LocalImportNotice> notices;

  String get summary {
    final parts = <String>[];
    if (added > 0) parts.add('新增 $added 本');
    if (existing > 0) parts.add('已存在 $existing 本');
    if (failures.isNotEmpty) parts.add('${failures.length} 本未导入');
    if (parts.isEmpty) parts.add('没有新增书籍');
    return parts.join(' · ');
  }

  LocalImportReport operator +(LocalImportReport other) => LocalImportReport(
        bookIds: [...bookIds, ...other.bookIds],
        added: added + other.added,
        existing: existing + other.existing,
        failures: [...failures, ...other.failures],
        notices: [...notices, ...other.notices],
      );
}

/// 同系列分卷合组：供 import review 页面使用。
/// [volumes] 与 saveLocalSeries 的签名对齐。
class LocalImportGroup {
  const LocalImportGroup({
    required this.seed,
    required this.title,
    required this.volumes,
    this.targetId,
    this.needsTarget = false,
  });
  final int seed;
  final String title;
  final List<({int bookId, String title})> volumes;
  final int? targetId;
  final bool needsTarget;
}

/// 根据 bookIds 分组生成 LocalImportGroup。
/// 单机版每个 id 独立成一个 group，让 UI 能正常渲染。
List<LocalImportGroup> localImportGroups(
  LocalBookStore books,
  List<int> ids,
) {
  return ids.map((id) {
    final title = books.book(id)?.title ?? '$id';
    return LocalImportGroup(
      seed: id,
      title: title,
      volumes: [(bookId: id, title: title)],
      needsTarget: false,
    );
  }).toList();
}

class LocalScanResult {
  const LocalScanResult({
    required this.report,
    required this.total,
    required this.unchanged,
    required this.warnings,
    required this.pending,
  });
  final LocalImportReport report;
  final int total, unchanged, pending;
  final List<String> warnings;

  String get summary => report.summary;
}

/// 导入的实际入口：先暂存选择、再按需转换格式，最后交给入库闭包。
Future<LocalImportReport> importLocalDocuments({
  required List<BookDocumentSelection> selections,
  required BookDocuments documents,
  required LocalBookStore books,
  required Future<Novel> Function(String name, String path) importFile,
  required Future<Novel?> Function(BookDocumentSelection selection) importSelection,
  bool updateProgress = true,
  bool releaseSources = false,
  void Function(Iterable<BookDocumentSelection> remaining)? onCleanupFailed,
  void Function(int done, int total)? onProgress,
}) async {
  final ids = <int>[];
  var added = 0, existing = 0, done = 0;
  var total = selections.length;
  final failures = <({String name, String message})>[];
  final notices = <LocalImportNotice>[];
  if (updateProgress) onProgress?.call(done, total);
  for (final selected in selections) {
    final owned = <BookDocumentSelection>[];
    Future<void> release(Iterable<BookDocumentSelection> items) async {
      final ready = items.toList();
      if (ready.isEmpty) return;
      try {
        await documents.releaseBooks(ready);
        owned.removeWhere(ready.contains);
      } catch (_) {
        // 书已入库，清理失败只在批次结束时重试，不把成功导入变成失败。
      }
    }

    try {
      final staged = await documents.stageForImport(selected);
      if (selected.token != null) owned.add(selected);
      if (!identical(staged, selected)) owned.add(staged);
      final prepared = staged.error != null
          ? [staged]
          : await documents.prepareBook(staged);
      if (prepared.isEmpty) throw const FormatException('文件中没有可导入的书籍');
      total += prepared.length - 1;
      for (final item in prepared) {
        if (!identical(item, staged) && !owned.contains(item)) owned.add(item);
        final result = await importSelection(item);
        if (result == null) {
          existing++;
        } else {
          added++;
          ids.add(result.id);
        }
      }
    } catch (error) {
      failures.add((name: selected.name, message: '$error'));
    } finally {
      await release(owned.toList());
      if (owned.isNotEmpty) onCleanupFailed?.call(owned);
      if (releaseSources) {
        try {
          await documents.releaseBooks([selected]);
        } catch (_) {
          onCleanupFailed?.call([selected]);
        }
      }
      done++;
      if (updateProgress) onProgress?.call(done, total);
    }
  }
  return LocalImportReport(
    bookIds: ids,
    added: added,
    existing: existing,
    failures: failures,
    notices: notices,
  );
}

/// 扫描 → 选中 → 入库的主链路。
Future<LocalScanResult> scanLocalBooks({
  required dynamic documents, // BookDocuments
  required dynamic snapshot, // BookScanSnapshot
  required Set<String> selectedTokens,
  required bool linkText,
  required Future<dynamic> Function(dynamic source) importSource,
  required bool Function() current,
  required void Function(int done, int total) onProgress,
}) async {
  final List scans = (snapshot as dynamic).books as List;
  final picked = selectedTokens.isEmpty
      ? scans
      : scans
          .where((b) => selectedTokens.contains((b as dynamic).token as String?))
          .toList();
  int done = 0;
  final ids = <int>[];
  int added = 0, existing = 0;
  final failures = <({String name, String message})>[];
  for (final entry in picked) {
    if (!current()) break;
    final book = entry as dynamic;
    try {
      final prepared = await importSource(book);
      if (prepared == null) {
        existing++;
      } else if (prepared is LocalImportReport) {
        added += prepared.added;
        existing += prepared.existing;
        ids.addAll(prepared.bookIds);
        failures.addAll(prepared.failures);
      } else {
        added++;
        // 与 Novel.id 的 int 类型保持一致。
        if (prepared.id case final int id) ids.add(id);
      }
    } catch (e) {
      failures.add((name: book.name as String, message: '$e'));
    } finally {
      done++;
      onProgress(done, picked.length);
    }
  }
  return LocalScanResult(
    report: LocalImportReport(
      bookIds: ids,
      added: added,
      existing: existing,
      failures: failures,
      notices: const [],
    ),
    total: (snapshot as dynamic).total as int? ?? picked.length,
    unchanged: (snapshot as dynamic).unchanged as int? ?? 0,
    pending: picked.length,
    warnings: const [],
  );
}
