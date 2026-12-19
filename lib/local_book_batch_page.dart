import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'catalog.dart';
import 'library_state.dart';
import 'local_books.dart';

/// 简化的本地书籍批量操作页。
/// 原实现提供重命名 / 分卷合并 / 批量移动 / 删除等；单机版保留勾选 + 删除。
class LocalBookBatchPage extends StatefulWidget {
  const LocalBookBatchPage({
    super.key,
    required this.books,
    required this.library,
    this.selected,
  });
  final LocalBookStore books;
  final LibraryState library;
  final Set<int>? selected;

  @override
  State<LocalBookBatchPage> createState() => _LocalBookBatchPageState();
}

Future<void> openLocalBookBatch(
  BuildContext context, {
  required LocalBookStore books,
  required LibraryState library,
  Set<int>? selected,
}) async {
  await pushNovelPage<void>(
    context,
    LocalBookBatchPage(books: books, library: library, selected: selected),
    reduceMotion: false,
  );
}

class _LocalBookBatchPageState extends State<LocalBookBatchPage> {
  late final Set<int> _selected = Set.from(widget.selected ?? const {});
  late List<Novel> _books;

  @override
  void initState() {
    super.initState();
    _books = widget.books.books.toList();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Atmosphere(
      child: GlassHeaderLayout(
    header: ArchiveHeaderBar(
      leading: GlassIconButton(
        icon: CupertinoIcons.back,
        label: '返回',
        onPressed: () => Navigator.pop(context),
      ),
      title: ArchiveRouteTitle(
        title: '本地书库',
        code: 'LOCAL / BATCH ${_selected.length}/${_books.length}',
      ),
      actions: _selected.isNotEmpty
          ? [
              GlassTextButton(
                onPressed: () => setState(() {
                  if (_selected.length == _books.length) _selected.clear();
                  else _selected.addAll(_books.map((b) => b.id));
                }),
                child: AppText(
                  _selected.length == _books.length ? '取消全选' : '全选',
                ),
              ),
              const SizedBox(width: 6),
              GlassIconButton(
                icon: CupertinoIcons.trash,
                label: '删除 ${_selected.length} 本',
                onPressed: () async {
                  if (_selected.isEmpty) return;
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (_) => AlertDialog(
                      title: AppText('删除 ${_selected.length} 本书？'),
                      content: const AppText('原文件不会被删除，只是从书架移除。'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: const AppText('取消'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(context, true),
                          child: const AppText('删除'),
                        ),
                      ],
                    ),
                  );
                  if (ok == true && mounted) {
                    for (final id in _selected) {
                      await widget.books.remove(id);
                    }
                    setState(() {
                      _books.removeWhere((b) => _selected.contains(b.id));
                      _selected.clear();
                    });
                  }
                },
              ),
            ]
          : const [],
    ),
    body: ListView.builder(
      padding: EdgeInsets.fromLTRB(
        24,
        MediaQuery.paddingOf(context).top + FrostedHeader.toolbarHeight + 24,
        24,
        MediaQuery.paddingOf(context).bottom + 36,
      ),
      itemCount: _books.length,
      itemBuilder: (context, i) {
        final book = _books[i];
        final chosen = _selected.contains(book.id);
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: ContentPanel(
            onTap: () => setState(() {
              if (chosen) _selected.remove(book.id);
              else _selected.add(book.id);
            }),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppText(book.title, maxLines: 1),
                      if (book.author case final a?)
                        AppText(a,
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                // Desktop selection: a plain tap on the row or the check mark
                // toggles the book, matching the other list pickers.
                Semantics(
                  label: chosen ? '取消选择 ${book.title}' : '选择 ${book.title}',
                  button: true,
                  child: ArchiveIcon(
                    chosen
                        ? CupertinoIcons.checkmark_circle_fill
                        : CupertinoIcons.circle,
                    size: 22,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
      ),
    ),
  );
}
