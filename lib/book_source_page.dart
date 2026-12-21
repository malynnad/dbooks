import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'book_source.dart';
import 'book_source_search_page.dart';
import 'feature_pages.dart';
import 'library_state.dart';

/// 书源管理页：导入 Legado 书源、启用/禁用、删除、搜索与测试解析。
class BookSourcePage extends StatefulWidget {
  const BookSourcePage({
    super.key,
    required this.state,
    required this.store,
  });

  final LibraryState state;
  final BookSourceStore store;

  @override
  State<BookSourcePage> createState() => _BookSourcePageState();
}

class _BookSourcePageState extends State<BookSourcePage> {
  final _search = TextEditingController();
  final _clipboard = TextEditingController();
  String? _busy;
  String? _error;
  String? _notice;
  String? _pendingDelete;
  bool _importExpanded = false;

  BookSourceStore get store => widget.store;

  @override
  void initState() {
    super.initState();
    _search.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _clipboard.dispose();
    super.dispose();
  }

  Future<void> _run(String label, Future<void> Function() action) async {
    if (_busy != null) return;
    setState(() {
      _busy = label;
      _error = null;
      _notice = null;
    });
    await WidgetsBinding.instance.endOfFrame;
    try {
      await action();
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (error) {
      if (mounted) setState(() => _error = '操作失败：$error');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _importFile() => _run('正在读取书源文件…', () async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const <String>['json', 'txt'],
      allowMultiple: false,
      withData: false,
    );
    final path = result?.files.singleOrNull?.path;
    if (path == null) return;
    final text = await File(path).readAsString();
    await _merge(text);
  });

  Future<void> _importClipboard() => _run('正在导入书源…', () async {
    final text = _clipboard.text.trim();
    if (text.isEmpty) {
      throw const FormatException('请先粘贴书源 JSON');
    }
    await _merge(text);
    _clipboard.clear();
  });

  Future<void> _merge(String text) async {
    final parsed = BookSourceParser.parse(text);
    if (parsed.sources.isEmpty) {
      throw FormatException(
        parsed.errors.isEmpty ? '未找到有效书源' : parsed.errors.first,
      );
    }
    final added = await store.merge(parsed.sources);
    if (mounted) {
      setState(() {
        _notice =
            '导入 ${parsed.sources.length} 个书源（新增 $added，更新 ${parsed.sources.length - added}）'
            '${parsed.errors.isEmpty ? '' : '，跳过 ${parsed.errors.length} 条'}';
        _importExpanded = false;
      });
    }
  }

  Future<void> _toggle(BookSource source, bool enabled) async {
    await store.setEnabled(source.url, enabled);
    if (mounted) setState(() {});
  }

  Future<void> _delete(BookSource source) async {
    if (_pendingDelete != source.url) {
      if (mounted) setState(() => _pendingDelete = source.url);
      return;
    }
    await store.remove(source.url);
    if (mounted) {
      setState(() {
        _pendingDelete = null;
        _notice = '已删除书源：${source.name}';
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: _busy == null,
    child: Scaffold(
      body: Atmosphere(
        child: GlassHeaderLayout(
          header: ArchiveHeaderBar(
            leading: GlassIconButton(
              icon: CupertinoIcons.back,
              label: '返回',
              onPressed: _busy == null ? () => Navigator.pop(context) : null,
            ),
            title: const ArchiveRouteTitle(
              title: '书源管理',
              code: 'LIBRARY / BOOK SOURCES',
            ),
          ),
          body: ListView(
            key: const ValueKey('book-source-scroll'),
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
                '导入你自己的书源',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              const AppText(
                '兼容阅读3（Legado）导出的书源 JSON。规则在本地解析，不依赖任何外部服务。',
              ),
              const SizedBox(height: 8),
              AppText(
                '当前 ${store.length} 个书源 · ${store.enabledCount} 个已启用',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),
              ContentPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    GlassTextButton(
                      key: const ValueKey('book-source-add-file'),
                      onPressed: _busy == null ? _importFile : null,
                      child: const AppText('从文件导入（.json / .txt）'),
                    ),
                    GlassTextButton(
                      key: const ValueKey('book-source-toggle-import'),
                      onPressed: _busy == null
                          ? () => setState(
                              () => _importExpanded = !_importExpanded,
                            )
                          : null,
                      child: AppText(_importExpanded ? '收起粘贴导入' : '粘贴 JSON 导入'),
                    ),
                    const SizedBox(height: 8),
                    GlassTextButton(
                      key: const ValueKey('book-source-online-search'),
                      onPressed: _busy != null || store.enabledCount == 0
                          ? null
                          : () => pushNovelPage<void>(
                                context,
                                BookSourceSearchPage(
                                  state: widget.state,
                                  store: store,
                                ),
                                reduceMotion: widget.state.reduceMotion,
                                slot: 'online-search',
                              ),
                      child: const AppText('在线搜书（测试链路）'),
                    ),
                    if (_importExpanded) ...[
                      const SizedBox(height: 12),
                      TextField(
                        controller: _clipboard,
                        key: const ValueKey('book-source-clipboard'),
                        maxLines: 5,
                        minLines: 3,
                        decoration: const InputDecoration(
                          hintText: '在此粘贴书源 JSON（单个或数组）',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        style: const TextStyle(fontSize: 13),
                      ),
                      const SizedBox(height: 10),
                      GlassTextButton(
                        key: const ValueKey('book-source-import-clipboard'),
                        onPressed: _busy == null ? _importClipboard : null,
                        child: const AppText('确认导入'),
                      ),
                    ],
                  ],
                ),
              ),
              if (_busy != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: AppText(_busy!),
                ),
              if (_error != null)
                _message(_error!, isError: true),
              if (_notice != null)
                _message(_notice!, isError: false),
              const SizedBox(height: 24),
              if (store.isNotEmpty) ...[
                sectionHeader(context, '书源列表', ''),
                const SizedBox(height: 10),
                TextField(
                  controller: _search,
                  key: const ValueKey('book-source-search'),
                  decoration: const InputDecoration(
                    hintText: '搜索名称、分组或网址',
                    prefixIcon: Icon(CupertinoIcons.search, size: 18),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  style: const TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
              ],
              for (final source in store.search(_search.text))
                _sourceTile(source),
              if (store.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48),
                  child: Center(
                    child: AppText(
                      '还没有书源，先导入一个吧',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _message(String text, {required bool isError}) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: Semantics(
      liveRegion: true,
      child: AppText(
        text,
        key: ValueKey(isError ? 'book-source-error' : 'book-source-notice'),
        style: TextStyle(
          color: isError
              ? Theme.of(context).colorScheme.error
              : Theme.of(context).colorScheme.onSurfaceVariant,
          fontSize: 13,
        ),
      ),
    ),
  );

  Widget _sourceTile(BookSource source) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: ContentPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppText(
                      source.name,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    AppText(
                      [
                        source.type.label,
                        if (source.group.isNotEmpty) source.group,
                        if (source.supportsSearch) '可搜索',
                      ].join(' · '),
                      style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              AppControls.toggle(
                context,
                key: ValueKey('book-source-toggle-${source.id}'),
                value: source.enabled,
                onChanged: (value) => _toggle(source, value),
              ),
            ],
          ),
          const SizedBox(height: 8),
          AppText(
            source.url,
            style: TextStyle(
              fontSize: 11,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: GlassTextButton(
                  key: ValueKey('book-source-detail-${source.id}'),
                  compact: true,
                  onPressed: () => pushNovelPage<void>(
                    context,
                    BookSourceDetailPage(source: source),
                    reduceMotion: widget.state.reduceMotion,
                    slot: ('book-source-detail', source.id),
                  ),
                  child: const AppText('查看规则'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: GlassTextButton(
                  key: ValueKey('book-source-delete-${source.id}'),
                  compact: true,
                  onPressed: _busy == null ? () => _delete(source) : null,
                  child: AppText(
                    _pendingDelete == source.url ? '再次点击确认删除' : '删除',
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// 只读展示书源的规则细节，方便排查导入结果。
class BookSourceDetailPage extends StatelessWidget {
  const BookSourceDetailPage({super.key, required this.source});
  final BookSource source;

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
            title: source.name,
            code: 'SOURCE / RULES',
          ),
        ),
        body: ListView(
          padding: featurePadding(context),
          children: [
            _ruleSection(context, '搜索规则', source.ruleSearch),
            _ruleSection(context, '详情规则', source.ruleBookInfo),
            _ruleSection(context, '目录规则', source.ruleToc),
            _ruleSection(context, '正文规则', source.ruleContent),
            _ruleSection(context, '发现规则', source.ruleExplore),
          ],
        ),
      ),
    ),
  );

  Widget _ruleSection(BuildContext context, String title, Map<String, String> rules) {
    if (rules.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          sectionHeader(context, title, ''),
          const SizedBox(height: 10),
          ContentPanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final entry in rules.entries) ...[
                  AppText(
                    entry.key,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  AppText(
                    entry.value,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
