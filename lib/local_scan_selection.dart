import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'book_documents.dart';

/// 扫描目录选择：显示 snapshot 里所有 token，用户勾选要导入的。
class LocalScanSelection extends StatefulWidget {
  const LocalScanSelection({super.key, required this.snapshot});
  final BookScanSnapshot snapshot;

  @override
  State<LocalScanSelection> createState() => _LocalScanSelectionState();
}

class _LocalScanSelectionState extends State<LocalScanSelection> {
  late final Set<String> _selected = {
    for (final book in widget.snapshot.books) book.token,
  };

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
      title: const ArchiveRouteTitle(
        title: '选择导入',
        code: 'LOCAL / SCAN SELECT',
      ),
      actions: [
        GlassTextButton(
          onPressed: () {
            setState(() => _selected
              ..clear()
              ..addAll(widget.snapshot.books.map((b) => b.token)));
          },
          child: const AppText('全选'),
        ),
        GlassTextButton(
          onPressed: () => setState(() => _selected.clear()),
          child: const AppText('清空'),
        ),
      ],
    ),
    body: ListView.builder(
      padding: EdgeInsets.fromLTRB(
        24,
        MediaQuery.paddingOf(context).top + FrostedHeader.toolbarHeight + 24,
        24,
        MediaQuery.paddingOf(context).bottom + 120,
      ),
      itemCount: widget.snapshot.books.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: AppText(
              '扫描到 ${widget.snapshot.books.length} 本，勾选要导入的：',
              style: const TextStyle(height: 1.6),
            ),
          );
        }
        final book = widget.snapshot.books[i - 1];
        final chosen = _selected.contains(book.token);
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: ContentPanel(
            onTap: () => setState(() {
              if (chosen) _selected.remove(book.token);
              else _selected.add(book.token);
            }),
            child: Row(
              children: [
                AppControls.toggle(
                  context,
                  value: chosen,
                  onChanged: (_) => setState(() {
                    if (chosen) _selected.remove(book.token);
                    else _selected.add(book.token);
                  }),
                ),
                const SizedBox(width: 12),
                Expanded(child: AppText(book.name, maxLines: 1)),
              ],
            ),
          ),
        );
      },
    ),
      ),
    ),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.fromLTRB(24, 0, 24, 16),
      child: GlassPillButton(
        icon: CupertinoIcons.tray_arrow_down,
        label: _selected.isEmpty ? '请选择要导入的书籍' : '导入 ${_selected.length} 本',
        onPressed: _selected.isEmpty
            ? null
            : () => Navigator.pop(context, Set<String>.from(_selected)),
      ),
    ),
  );
}
