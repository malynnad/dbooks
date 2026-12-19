import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'bookmark_library_page.dart';
import 'catalog.dart';
import 'dock_layout.dart';
import 'feature_pages.dart';
import 'library_state.dart';
import 'offline_repository.dart';
import 'ui_notifiers.dart';

class MyPage extends StatelessWidget {
  const MyPage({
    super.key,
    required this.state,
    required this.repository,
    this.showHeader = true,
    this.onOpenHistory,
  });
  final LibraryState state;
  final NovelRepository repository;
  final bool showHeader;
  final void Function(BuildContext context)? onOpenHistory;

  Widget buildHeader(BuildContext context) => const Align(
    alignment: Alignment.centerLeft,
    child: ArchiveMasthead(title: '我的', code: '04 / PERSONAL ARCHIVE'),
  );

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showHeader)
          Padding(
            padding: EdgeInsets.fromLTRB(
              24,
              MediaQuery.paddingOf(context).top + 12,
              24,
              4,
            ),
            child: const Align(
              alignment: Alignment.centerLeft,
              child: ArchiveMasthead(title: '我的', code: 'COLLECTION / REGION'),
            ),
          ),
        Expanded(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                key: const PageStorageKey('my-page'),
                padding: EdgeInsets.fromLTRB(
                  24,
                  8,
                  24,
                  DockLayout.scrollPaddingOf(context),
                ),
                children: [
                  if (onOpenHistory case final openHistory?)
                    FeatureEntry(
                      key: const ValueKey('my-reading-history'),
                      title: '阅读历史',
                      subtitle: '回看最近读过的书与阅读位置',
                      icon: CupertinoIcons.clock,
                      onTap: () => openHistory(context),
                    ),
                  if (onOpenHistory != null) const SizedBox(height: 14),
                  ActiveListenableBuilder(
                    listenable: state.bookmarkChanges,
                    builder: (context) {
                      final count = libraryBookmarks(
                        state,
                        books: repository is OfflineNovelRepository
                            ? (repository as OfflineNovelRepository).local
                            : null,
                      ).length;
                      return FeatureEntry(
                        key: const ValueKey('my-bookmarks'),
                        title: '书签',
                        subtitle: count == 0 ? '收藏喜欢的句子与阅读位置' : '$count 条书签与摘录',
                        icon: CupertinoIcons.bookmark,
                        onTap: () => pushNovelPage<void>(
                          context,
                          BookmarkLibraryPage(state: state, repository: repository),
                          reduceMotion: state.reduceMotion,
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
