import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'book_source.dart';
import 'book_source_service.dart';
import 'feature_pages.dart';
import 'library_state.dart';

/// 在线搜书测试页：选书源、输关键词，跑通 搜索→详情→目录→正文 链路。
/// 每一步的诊断日志都直接显示，方便实测定位问题。
class BookSourceSearchPage extends StatefulWidget {
  const BookSourceSearchPage({
    super.key,
    required this.state,
    required this.store,
    this.initialSource,
  });

  final LibraryState state;
  final BookSourceStore store;
  final BookSource? initialSource;

  @override
  State<BookSourceSearchPage> createState() => _BookSourceSearchPageState();
}

class _BookSourceSearchPageState extends State<BookSourceSearchPage> {
  final _keyword = TextEditingController();
  late BookSourceService _service;
  BookSource? _source;
  List<LegadoBook> _results = const <LegadoBook>[];
  final List<String> _logs = <String>[];
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _service = BookSourceService(onLog: _appendLog);
    final candidates = widget.store.sources.where((s) => s.enabled && s.supportsSearch).toList();
    _source = widget.initialSource ??
        (candidates.isEmpty ? null : candidates.first);
    if (_source != null) {
      _appendLog('已选书源: ${_source!.name}（共 ${candidates.length} 个可搜索书源）');
    } else {
      _appendLog('没有可搜索的书源，请先到书源管理导入并启用');
    }
  }

  @override
  void dispose() {
    _service.dispose();
    _keyword.dispose();
    super.dispose();
  }

  void _appendLog(String message) {
    if (!mounted) return;
    setState(() => _logs.add(message));
  }

  Future<void> _search() async {
    final source = _source;
    final keyword = _keyword.text.trim();
    if (source == null) {
      if (mounted) setState(() => _error = '请先选择一个可搜索的书源');
      return;
    }
    if (keyword.isEmpty) {
      if (mounted) setState(() => _error = '请输入搜索关键词');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _results = const <LegadoBook>[];
      _logs.clear();
    });
    _appendLog('开始搜索「$keyword」…');
    try {
      final books = await _service.search(source, keyword);
      if (mounted) setState(() => _results = books);
      _appendLog('搜索完成，共 ${books.length} 本');
    } catch (error) {
      _appendLog('搜索出错: $error');
      if (mounted) setState(() => _error = '搜索失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: !_busy,
    child: Scaffold(
      body: Atmosphere(
        child: GlassHeaderLayout(
          header: ArchiveHeaderBar(
            leading: GlassIconButton(
              icon: CupertinoIcons.back,
              label: '返回',
              onPressed: _busy ? null : () => Navigator.pop(context),
            ),
            title: const ArchiveRouteTitle(
              title: '在线搜书',
              code: 'SOURCE / SEARCH',
            ),
          ),
          body: ListView(
            key: const ValueKey('book-source-search-scroll'),
            padding: EdgeInsets.fromLTRB(
              24,
              MediaQuery.paddingOf(context).top +
                  FrostedHeader.toolbarHeight +
                  20,
              24,
              MediaQuery.paddingOf(context).bottom + 32,
            ),
            children: [
              const AppText(
                '测试书源链路',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              const AppText(
                '用真实书源跑一遍搜索，下面的诊断日志会显示每一步的结果。',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 20),
              ContentPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _sourcePicker(),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _keyword,
                      key: const ValueKey('online-search-keyword'),
                      decoration: const InputDecoration(
                        hintText: '输入书名或作者',
                        prefixIcon: Icon(CupertinoIcons.search, size: 18),
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      style: const TextStyle(fontSize: 13),
                      onSubmitted: (_) => _busy ? null : _search(),
                    ),
                    const SizedBox(height: 12),
                    GlassTextButton(
                      key: const ValueKey('online-search-go'),
                      onPressed: _busy || _source == null ? null : _search,
                      child: AppText(_busy ? '搜索中…' : '搜索'),
                    ),
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                AppText(
                  _error!,
                  key: const ValueKey('online-search-error'),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 13,
                  ),
                ),
              ],
              const SizedBox(height: 24),
              sectionHeader(context, '诊断日志', 'DIAGNOSTICS'),
              const SizedBox(height: 10),
              ContentPanel(
                child: _logs.isEmpty
                    ? const AppText('暂无日志', style: TextStyle(fontSize: 12))
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final log in _logs) ...[
                            AppText(
                              log,
                              style: TextStyle(
                                fontSize: 11,
                                fontFamily: 'monospace',
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 4),
                          ],
                        ],
                      ),
              ),
              const SizedBox(height: 24),
              sectionHeader(context, '搜索结果', '${_results.length} 本'),
              const SizedBox(height: 10),
              for (final book in _results) _bookTile(book),
              if (!_busy && _logs.isNotEmpty && _results.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: AppText('没有结果，请看上面的诊断日志',
                        style: TextStyle(fontSize: 13)),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _sourcePicker() {
    final candidates =
        widget.store.sources.where((s) => s.enabled && s.supportsSearch).toList();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.3),
        ),
      ),
      child: DropdownButton<BookSource>(
        value: _source != null && candidates.contains(_source) ? _source : null,
        hint: const AppText('选择可搜索的书源', style: TextStyle(fontSize: 13)),
        isExpanded: true,
        underline: const SizedBox.shrink(),
        items: [
          for (final source in candidates)
            DropdownMenuItem<BookSource>(
              value: source,
              child: AppText(
                '${source.name}${source.group.isEmpty ? '' : ' · ${source.group}'}',
                style: const TextStyle(fontSize: 13),
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: _busy
            ? null
            : (value) {
                setState(() {
                  _source = value;
                  _results = const <LegadoBook>[];
                  _logs.clear();
                });
                if (value != null) _appendLog('已选书源: ${value.name}');
              },
      ),
    );
  }

  Widget _bookTile(LegadoBook book) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: ContentPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppText(
            book.name,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          AppText(
            [if (book.author.isNotEmpty) book.author, book.wordCount, book.kind]
                .where((s) => s.isNotEmpty)
                .join(' · '),
            style: TextStyle(
              fontSize: 11,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          if (book.intro.isNotEmpty) ...[
            const SizedBox(height: 6),
            AppText(
              book.intro,
              maxLines: 2,
              style: const TextStyle(fontSize: 12),
            ),
          ],
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: GlassTextButton(
              compact: true,
              onPressed: () => pushNovelPage<void>(
                context,
                BookSourceChainPage(
                  state: widget.state,
                  source: _source!,
                  book: book,
                ),
                reduceMotion: widget.state.reduceMotion,
                slot: ('online-book', book.url),
              ),
              child: const AppText('测试详情 / 目录 / 正文'),
            ),
          ),
        ],
      ),
    ),
  );
}

/// 单本书的链路测试：详情 → 目录 → 正文，逐级验证。
class BookSourceChainPage extends StatefulWidget {
  const BookSourceChainPage({
    super.key,
    required this.state,
    required this.source,
    required this.book,
  });

  final LibraryState state;
  final BookSource source;
  final LegadoBook book;

  @override
  State<BookSourceChainPage> createState() => _BookSourceChainPageState();
}

class _BookSourceChainPageState extends State<BookSourceChainPage> {
  late final BookSourceService _service;
  final List<String> _logs = <String>[];
  LegadoBook? _detail;
  List<LegadoChapter> _chapters = const <LegadoChapter>[];
  String? _content;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _service = BookSourceService(onLog: _log);
  }

  @override
  void dispose() {
    _service.dispose();
    super.dispose();
  }

  void _log(String message) {
    if (!mounted) return;
    setState(() => _logs.add(message));
  }

  Future<void> _run(String label, Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _logs.clear();
    });
    _log('$label…');
    try {
      await action();
    } catch (error) {
      _log('失败: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadDetail() => _run('加载详情', () async {
    final detail = await _service.bookInfo(widget.source, widget.book);
    if (detail == null) {
      _log('详情解析返回空');
      return;
    }
    if (mounted) setState(() => _detail = detail);
    _log('详情标题: ${detail.name}');
    _log('简介长度: ${detail.intro.length}');
  });

  Future<void> _loadToc() => _run('加载目录', () async {
    final book = _detail ?? widget.book;
    final chapters = await _service.toc(widget.source, book);
    if (mounted) setState(() => _chapters = chapters);
    _log('目录条目: ${chapters.length}');
  });

  Future<void> _loadContent(LegadoChapter chapter) => _run('加载正文', () async {
    final content = await _service.content(widget.source, chapter);
    if (mounted) setState(() => _content = content.text);
    _log('章节: ${chapter.title}');
    _log('正文长度: ${content.text.length}');
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Atmosphere(
      child: GlassHeaderLayout(
        header: ArchiveHeaderBar(
          leading: GlassIconButton(
            icon: CupertinoIcons.back,
            label: '返回',
            onPressed: _busy ? null : () => Navigator.pop(context),
          ),
          title: ArchiveRouteTitle(
            title: widget.book.name,
            code: 'SOURCE / CHAIN',
          ),
        ),
        body: ListView(
          padding: featurePadding(context),
          children: [
            sectionHeader(context, '链路测试', ''),
            const SizedBox(height: 10),
            ContentPanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GlassTextButton(
                    compact: true,
                    onPressed: _busy ? null : _loadDetail,
                    child: const AppText('① 加载详情'),
                  ),
                  const SizedBox(height: 8),
                  GlassTextButton(
                    compact: true,
                    onPressed: _busy ? null : _loadToc,
                    child: const AppText('② 加载目录'),
                  ),
                ],
              ),
            ),
            if (_detail != null) ...[
              const SizedBox(height: 20),
              sectionHeader(context, '书籍详情', ''),
              const SizedBox(height: 10),
              ContentPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppText(_detail!.name,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    AppText(
                      [
                        _detail!.author,
                        _detail!.lastChapter,
                        _detail!.wordCount,
                      ].where((s) => s.isNotEmpty).join(' · '),
                      style: TextStyle(
                          fontSize: 11,
                          color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                    if (_detail!.intro.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      AppText(_detail!.intro,
                          maxLines: 6,
                          style: const TextStyle(fontSize: 12)),
                    ],
                  ],
                ),
              ),
            ],
            if (_chapters.isNotEmpty) ...[
              const SizedBox(height: 20),
              sectionHeader(context, '目录（${_chapters.length}）', ''),
              const SizedBox(height: 10),
              ContentPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final chapter in _chapters.take(50))
                      GlassTextButton(
                        compact: true,
                        onPressed: _busy ? null : () => _loadContent(chapter),
                        child: AppText(
                          '${chapter.title}${chapter.isVip ? ' · VIP' : ''}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            if (_content != null) ...[
              const SizedBox(height: 20),
              sectionHeader(context, '正文', ''),
              const SizedBox(height: 10),
              ContentPanel(
                child: AppText(
                  _content!.isEmpty ? '（正文为空）' : _content!,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ],
            const SizedBox(height: 20),
            sectionHeader(context, '诊断日志', 'DIAGNOSTICS'),
            const SizedBox(height: 10),
            ContentPanel(
              child: _logs.isEmpty
                  ? const AppText('暂无日志', style: TextStyle(fontSize: 12))
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final log in _logs) ...[
                          AppText(
                            log,
                            style: TextStyle(
                              fontSize: 11,
                              fontFamily: 'monospace',
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 4),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
    ),
  );
}
