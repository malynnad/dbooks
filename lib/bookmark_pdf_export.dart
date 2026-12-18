import 'dart:convert';

import 'package:flutter/widgets.dart';

import 'app_interactions.dart';
import 'archive_design.dart';
import 'catalog.dart';
import 'library_state.dart';
import 'local_platform.dart';

/// 把一本书的全部书签/批注交给原生排成 A4 矢量 PDF（档案风，系统字体）。
/// 排版与分页在 Android 侧完成，Dart 只负责组织数据与文件命名。
Future<void> exportBookmarksPdf(
  BuildContext context, {
  required LibraryState state,
  required int novelId,
  Novel? novel,
}) async {
  final marks = state.bookmarksFor(novelId);
  if (marks.isEmpty) {
    showNovelFeedback(context, '这本书还没有书签');
    return;
  }
  final book = novel ?? state.cachedNovel(novelId);
  final title = book?.title.trim().isNotEmpty == true ? book!.title.trim() : '未命名';
  final code = ArchiveDesign.fileCode(novelId);

  final chapters = <String, List<Map<String, Object?>>>{};
  for (final mark in marks) {
    final chapter = mark.chapterTitle.trim().isEmpty
        ? '未分章'
        : mark.chapterTitle.trim();
    (chapters[chapter] ??= []).add({
      'quote': mark.quote.trim(),
      'note': mark.note.trim(),
      'kind': mark.kindLabel,
      'at': _stamp(mark),
    });
  }

  final payload = jsonEncode({
    'title': title,
    'author': book?.author.trim() ?? '',
    'code': code,
    'generatedAt': _now(),
    'total': marks.length,
    'chapters': [
      for (final entry in chapters.entries)
        {'title': entry.key, 'marks': entry.value},
    ],
  });
  final safeTitle = title.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
  try {
    final saved = await LocalPlatform.exportBookmarksPdf(
      payload,
      '读书笔记-$safeTitle-$code.pdf',
    );
    if (!context.mounted) return;
    showNovelFeedback(
      context,
      saved == true ? '已导出 ${marks.length} 条书签' : '已取消导出',
    );
  } catch (_) {
    if (context.mounted) showNovelFeedback(context, '导出失败，请重试');
  }
}

String _stamp(ReaderBookmark mark) {
  final at = mark.createdAt;
  if (at == null) return '';
  final offset = mark.createdOffsetMinutes;
  // createdAt 以 UTC 保存；有记录时还原写入时的时区，旧数据退回本机时区。
  final local = offset == null ? at.toLocal() : at.add(Duration(minutes: offset));
  return '${local.year}-${_two(local.month)}-${_two(local.day)} '
      '${_two(local.hour)}:${_two(local.minute)}';
}

String _now() {
  final t = DateTime.now();
  return '${t.year}-${_two(t.month)}-${_two(t.day)} ${_two(t.hour)}:${_two(t.minute)}';
}

String _two(int value) => value.toString().padLeft(2, '0');
