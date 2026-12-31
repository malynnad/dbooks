import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'app_interactions.dart' show showNovelFeedback;
import 'app_ui.dart' show AppText, GlassTextButton;
import 'archive_design.dart' show ArchiveDesign, ArchiveSection;
import 'book_documents.dart' show BookDocumentSelection;
import 'epub_workshop_core.dart';
import 'feature_pages.dart' show featurePadding;
import 'library_state.dart';
import 'local_book_edit_widgets.dart'
    show LocalBookEditField, LocalBookEditLayout;
import 'local_book_importer.dart' show LocalBookImporter;
import 'local_books.dart' show LocalBookStore;

/// 独立的书籍制作页：合并多本 EPUB，或将单本/多本 TXT 转成 EPUB；
/// 可编辑章节名称、设置书名/作者/简介/语言与封面，并导出或导出并导入书库。
class EpubWorkshopPage extends StatefulWidget {
  const EpubWorkshopPage({
    super.key,
    required this.books,
    required this.library,
    required this.importer,
  });

  final LocalBookStore books;
  final LibraryState library;
  final LocalBookImporter importer;

  @override
  State<EpubWorkshopPage> createState() => _EpubWorkshopPageState();
}

class _EpubWorkshopPageState extends State<EpubWorkshopPage> {
  EpubWorkshopMode _mode = EpubWorkshopMode.epub;
  final _files = <String>[];
  final _title = TextEditingController();
  final _author = TextEditingController();
  final _description = TextEditingController();
  final _language = TextEditingController(text: 'zh-CN');
  String? _coverPath;
  bool _busy = false;
  String? _error, _progress;
  bool _titleEdited = false;
  final _chapters = <WorkshopChapterDraft>[];
  final _chapterTitles = <String>[];
  final _chapterControllers = <TextEditingController>[];
  bool _chaptersLoading = false;
  String? _chapterError;
  int _chapterRequest = 0;

  @override
  void initState() {
    super.initState();
    _title.addListener(() {
      if (_title.text.trim().isNotEmpty) _titleEdited = true;
    });
  }

  @override
  void dispose() {
    for (final controller in _chapterControllers) {
      controller.dispose();
    }
    _title.dispose();
    _author.dispose();
    _description.dispose();
    _language.dispose();
    super.dispose();
  }

  Future<void> _pickFiles() async {
    if (_busy) return;
    final isEpub = _mode == EpubWorkshopMode.epub;
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: isEpub ? const ['epub'] : const ['txt'],
      allowMultiple: true,
      withData: false,
    );
    final picked = [
      for (final file in result?.files ?? const <PlatformFile>[])
        if (file.path != null) file.path!,
    ];
    if (picked.isEmpty || !mounted) return;
    setState(() {
      for (final path in picked) {
        if (!_files.contains(path)) _files.add(path);
      }
      _error = null;
      if (!_titleEdited && _title.text.trim().isEmpty) {
        _title.text = _stemOf(picked.first);
      }

    });
    _reloadChapters();
  }

  void _switchMode(EpubWorkshopMode mode) {
    if (_busy || mode == _mode) return;
    setState(() {
      _mode = mode;
      _files.clear();
      _error = null;
    });
    _clearChapters();
  }

  void _move(int from, int to) {
    if (_busy || to < 0 || to >= _files.length) return;
    setState(() {
      final path = _files.removeAt(from);
      _files.insert(to, path);
    });
    _reloadChapters();
  }

  void _removeFile(int index) {
    if (_busy) return;
    setState(() => _files.removeAt(index));
    _reloadChapters();
  }

  void _clearChapters() {
    _chapterRequest++;
    setState(() {
      _chapters.clear();
      _chapterTitles.clear();
      for (final controller in _chapterControllers) {
        controller.dispose();
      }
      _chapterControllers.clear();
      _chaptersLoading = false;
      _chapterError = null;
    });
  }

  Future<void> _reloadChapters() async {
    final requestId = ++_chapterRequest;
    if (_files.isEmpty) {
      _clearChapters();
      return;
    }
    setState(() {
      _chaptersLoading = true;
      _chapterError = null;
    });
    try {
      final drafts = await inspectWorkshopChapters(
        List.unmodifiable(_files),
        mode: _mode,
      );
      if (!mounted || requestId != _chapterRequest) return;
      for (final controller in _chapterControllers) {
        controller.dispose();
      }
      _chapterControllers
        ..clear()
        ..addAll([
          for (final draft in drafts)
            TextEditingController(text: draft.title),
        ]);
      setState(() {
        _chapters
          ..clear()
          ..addAll(drafts);
        _chapterTitles
          ..clear()
          ..addAll([for (final draft in drafts) draft.title]);
        _chaptersLoading = false;
      });
    } catch (error) {
      if (!mounted || requestId != _chapterRequest) return;
      setState(() {
        for (final controller in _chapterControllers) {
          controller.dispose();
        }
        _chapterControllers.clear();
        _chapters.clear();
        _chapterTitles.clear();
        _chaptersLoading = false;
        _chapterError =
            '章节解析失败（仍可生成）：${error.toString().replaceFirst('Exception: ', '')}';
      });
    }
  }

  Future<void> _batchReplaceChapters() async {
    if (_busy || _chapterTitles.isEmpty) return;
    final find = TextEditingController();
    final replaceWith = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const AppText('批量替换章节名'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LocalBookEditField(
              label: '查找',
              controller: find,
              enabled: true,
            ),
            const SizedBox(height: 16),
            LocalBookEditField(
              label: '替换为',
              controller: replaceWith,
              enabled: true,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const AppText('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const AppText('全部替换'),
          ),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      find.dispose();
      replaceWith.dispose();
    });
    if (confirmed != true || !mounted) return;
    final needle = find.text;
    if (needle.isEmpty) return;
    final replacement = replaceWith.text;
    var count = 0;
    for (var i = 0; i < _chapterTitles.length; i++) {
      if (!_chapterTitles[i].contains(needle)) continue;
      final updated = _chapterTitles[i].replaceAll(needle, replacement);
      _chapterTitles[i] = updated;
      _chapterControllers[i].text = updated;
      count++;
    }
    if (mounted) {
      showNovelFeedback(context, '已替换 $count 个章节名');
    }
  }

  void _resetChapterTitles() {
    if (_busy) return;
    for (var i = 0; i < _chapters.length; i++) {
      _chapterTitles[i] = _chapters[i].title;
      _chapterControllers[i].text = _chapters[i].title;
    }
  }

  void _normalizeChapterTitles() {
    if (_busy || _chapterTitles.isEmpty) return;
    final normalized = normalizeWorkshopChapterTitles(_chapterTitles);
    var changed = 0;
    for (var i = 0; i < normalized.length; i++) {
      if (normalized[i] == _chapterTitles[i]) continue;
      _chapterTitles[i] = normalized[i];
      _chapterControllers[i].text = normalized[i];
      changed++;
    }
    if (mounted) {
      showNovelFeedback(
        context,
        changed == 0 ? '章节名格式已一致' : '已统一 $changed 个章节名',
      );
    }
  }

  Future<void> _pickCover() async {
    if (_busy) return;
    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: false,
      withData: false,
    );
    final path = result?.files.singleOrNull?.path;
    if (path == null || !mounted) return;
    setState(() => _coverPath = path);
  }

  Future<void> _build({required bool importAfter}) async {
    if (_busy || _chaptersLoading) return;
    final minFiles = _mode == EpubWorkshopMode.epub ? 2 : 1;
    if (_files.length < minFiles) {
      setState(() => _error = '请至少选择 $minFiles 个${_mode == EpubWorkshopMode.epub ? ' EPUB ' : ' TXT '}文件');
      return;
    }
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '请填写书名');
      return;
    }
    String? outputPath;
    if (importAfter) {
      final dir = await getTemporaryDirectory();
      final workshop = Directory('${dir.path}/dbooks-workshop');
      await workshop.create(recursive: true);
      outputPath =
          '${workshop.path}/${DateTime.now().microsecondsSinceEpoch}.epub';
    } else {
      outputPath = await FilePicker.platform.saveFile(
        dialogTitle: '保存合成后的 EPUB',
        fileName: _safeFileName(title),
        type: FileType.custom,
        allowedExtensions: const ['epub'],
      );
      if (outputPath == null || !mounted) return;
      if (!outputPath.toLowerCase().endsWith('.epub')) {
        outputPath = '$outputPath.epub';
      }
    }

    setState(() {
      _busy = true;
      _error = null;
      _progress = '正在准备…';
    });
    try {
      final result = await buildWorkshopEpub(
        List.unmodifiable(_files),
        mode: _mode,
        meta: EpubWorkshopMeta(
          title: title,
          author: _author.text,
          description: _description.text,
          language: _language.text,
          coverPath: _coverPath,
        ),
        outputPath: outputPath,
        chapterTitles: _chapterTitles.isEmpty ? null : List.unmodifiable(_chapterTitles),
        onProgress: (message) {
          if (mounted) setState(() => _progress = message);
        },
      );
      if (importAfter) {
        if (!mounted) return;
        setState(() => _progress = '正在导入书库…');
        await widget.importer.run(
          context,
          selectedBooks: [
            BookDocumentSelection(name: '$title.epub', path: outputPath),
          ],
        );
        if (!mounted) return;
        String? downloadPath;
        try {
          setState(() => _progress = '正在保存到下载目录…');
          downloadPath = await _copyToDownloads(outputPath, title);
        } catch (_) {}
        if (!mounted) return;
        showNovelFeedback(
          context,
          downloadPath == null
              ? '已合成 ${result.volumes} 卷、${result.chapters} 章并导入书库'
              : '已导入书库，并保存成品到下载目录：$downloadPath',
        );
      } else if (mounted) {
        showNovelFeedback(context, '已保存《$title》到 $outputPath');
      }
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.pop(context, true);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is FormatException
              ? error.message
              : '制作失败：${error.toString().replaceFirst('Exception: ', '')}';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
        canPop: !_busy,
        child: LocalBookEditLayout(
          title: '制作 EPUB',
          code: 'LOCAL / EPUB WORKSHOP',
          onBack: _busy ? null : () => Navigator.pop(context),
          primaryKey: const ValueKey('workshop-export-import'),
          primaryLabel: _busy ? '正在处理' : '导出并导入',
          primaryIcon: CupertinoIcons.book_fill,
          onPrimary: _busy ? null : () => _build(importAfter: true),
          secondaryKey: const ValueKey('workshop-export-only'),
          secondaryLabel: '仅导出',
          secondaryIcon: CupertinoIcons.share_up,
          onSecondary: _busy ? null : () => _build(importAfter: false),
          slivers: [
            SliverPadding(
              padding: featurePadding(context).copyWith(bottom: 12),
              sliver: SliverToBoxAdapter(child: _content()),
            ),
          ],
        ),
      );

  Widget _content() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const ArchiveSection(title: '制作方式', code: '01 / MODE'),
          const SizedBox(height: 16),
          _modeSelector(),
          const SizedBox(height: 30),
          ArchiveSection(
            title: '选择文件',
            code: '02 / SOURCES',
            subtitle: _mode == EpubWorkshopMode.epub
                ? '按顺序合并，每份文件成为一卷；可用右侧箭头调整顺序'
                : '支持单本 TXT 或多本按顺序合并，每份文件成为一卷',
          ),
          const SizedBox(height: 16),
          _fileList(),
          const SizedBox(height: 30),
          _chapterEditor(),
          const SizedBox(height: 30),
          const ArchiveSection(title: '书籍信息', code: '04 / METADATA'),
          const SizedBox(height: 18),
          _coverPicker(),
          const SizedBox(height: 20),
          LocalBookEditField(
            label: '书名',
            controller: _title,
            inputKey: const ValueKey('workshop-title'),
            enabled: !_busy,
            placeholder: '合成后的书名',
          ),
          const SizedBox(height: 20),
          LocalBookEditField(
            label: '作者',
            controller: _author,
            inputKey: const ValueKey('workshop-author'),
            enabled: !_busy,
            placeholder: '可选',
          ),
          const SizedBox(height: 20),
          LocalBookEditField(
            label: '简介',
            controller: _description,
            inputKey: const ValueKey('workshop-description'),
            enabled: !_busy,
            maxLength: 1000,
            minLines: 2,
            maxLines: 4,
            placeholder: '可选',
          ),
          const SizedBox(height: 20),
          LocalBookEditField(
            label: '语言',
            controller: _language,
            inputKey: const ValueKey('workshop-language'),
            enabled: !_busy,
            placeholder: 'zh-CN',
          ),
          if (_progress != null) ...[
            const SizedBox(height: 20),
            AppText(_progress!, key: const ValueKey('workshop-progress')),
          ],
          if (_error != null) ...[
            const SizedBox(height: 16),
            AppText(
              _error!,
              key: const ValueKey('workshop-error'),
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 13,
              ),
            ),
          ],
        ],
      );

  Widget _modeSelector() {
    final colors = Theme.of(context).colorScheme;
    Widget choice(EpubWorkshopMode mode, String label, String hint) {
      final active = _mode == mode;
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _switchMode(mode),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: active
                  ? colors.primary.withValues(alpha: .14)
                  : colors.surface.withValues(alpha: .5),
              border: Border.all(
                color: active
                    ? colors.primary.withValues(alpha: .55)
                    : colors.outlineVariant.withValues(alpha: .4),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppText(
                  label,
                  style: TextStyle(
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? colors.primary : colors.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                AppText(
                  hint,
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        choice(EpubWorkshopMode.epub, '合并 EPUB', '多本 EPUB 按序合为一本'),
        const SizedBox(width: 12),
        choice(EpubWorkshopMode.txt, 'TXT 转 EPUB', '单本或多本 TXT 分章转 EPUB'),
      ],
    );
  }

  Widget _fileList() {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GlassTextButton(
          key: const ValueKey('workshop-pick-files'),
          onPressed: _busy ? null : _pickFiles,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(CupertinoIcons.add, size: 16, color: colors.primary),
              const SizedBox(width: 8),
              AppText('添加${_mode == EpubWorkshopMode.epub ? ' EPUB ' : ' TXT '}文件'),
            ],
          ),
        ),
        if (_files.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: AppText(
                '尚未选择文件',
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
            ),
          )
        else
          for (var i = 0; i < _files.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  color: colors.surface.withValues(alpha: .55),
                  border: Border.all(
                    color: colors.outlineVariant.withValues(alpha: .35),
                  ),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 22,
                      child: AppText(
                        '${i + 1}',
                        style: TextStyle(
                            fontSize: 12, color: colors.onSurfaceVariant),
                      ),
                    ),
                    Expanded(
                      child: AppText(
                        _stemOf(_files[i]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    _smallAction(
                      icon: CupertinoIcons.arrow_up,
                      label: '上移',
                      enabled: !_busy && i > 0,
                      onTap: () => _move(i, i - 1),
                    ),
                    _smallAction(
                      icon: CupertinoIcons.arrow_down,
                      label: '下移',
                      enabled: !_busy && i < _files.length - 1,
                      onTap: () => _move(i, i + 1),
                    ),
                    _smallAction(
                      icon: CupertinoIcons.xmark,
                      label: '移除',
                      enabled: !_busy,
                      onTap: () => _removeFile(i),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Widget _smallAction({
    required IconData icon,
    required String label,
    required bool enabled,
    required VoidCallback onTap,
  }) => IconButton(
        icon: Icon(icon, size: 15),
        tooltip: label,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 28, height: 28),
        onPressed: enabled ? onTap : null,
      );

  Widget _chapterEditor() {
    final scheme = Theme.of(context).colorScheme;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(ArchiveDesign.panelRadius),
      borderSide: BorderSide.none,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ArchiveSection(
          title: '章节名称',
          code: '03 / CHAPTERS',
          subtitle: _mode == EpubWorkshopMode.txt
              ? '可逐章修改，目录与正文标题同步；可一键统一编号前缀与格式'
              : '可逐章修改目录标题；EPUB 正文内原有标题保持不变',
        ),
        const SizedBox(height: 16),
        if (_chaptersLoading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: AppText(
                '正在解析章节…',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
          )
        else if (_chapterError != null)
          AppText(
            _chapterError!,
            style: TextStyle(fontSize: 12, color: scheme.error),
          )
        else if (_chapters.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: AppText(
                '选择文件后可在此编辑章节名称',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
          )
        else ...[
          Row(
            children: [
              AppText(
                '共 ${_chapters.length} 章',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              const Spacer(),
              GlassTextButton(
                key: const ValueKey('workshop-normalize-chapters'),
                onPressed: _busy ? null : _normalizeChapterTitles,
                child: const AppText('统一格式'),
              ),
              const SizedBox(width: 8),
              GlassTextButton(
                onPressed: _busy ? null : _resetChapterTitles,
                child: const AppText('恢复原名'),
              ),
              const SizedBox(width: 8),
              GlassTextButton(
                key: const ValueKey('workshop-replace-chapters'),
                onPressed: _busy ? null : _batchReplaceChapters,
                child: const AppText('批量替换'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 300,
            child: ListView.separated(
              itemCount: _chapters.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) => Row(
                children: [
                  SizedBox(
                    width: 108,
                    child: AppText(
                      '${index + 1}. ${_chapters[index].volume}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      key: ValueKey('workshop-chapter-$index'),
                      controller: _chapterControllers[index],
                      enabled: !_busy,
                      maxLength: 160,
                      onChanged: (value) => _chapterTitles[index] = value,
                      style: TextStyle(fontSize: 14, color: scheme.onSurface),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: true,
                        fillColor: scheme.onSurface.withValues(alpha: .045),
                        border: border,
                        enabledBorder: border,
                        focusedBorder: border,
                        disabledBorder: border,
                        counterText: '',
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _coverPicker() {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        Container(
          width: 72,
          height: 100,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: colors.surfaceContainerHighest.withValues(alpha: .6),
            border: Border.all(
              color: colors.outlineVariant.withValues(alpha: .4),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: _coverPath == null
              ? Icon(CupertinoIcons.photo, color: colors.onSurfaceVariant)
              : Image.file(File(_coverPath!), fit: BoxFit.cover),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppText('书籍封面', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              AppText(
                _coverPath == null ? '未设置，将使用第一卷的封面' : '已选择封面图片',
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  GlassTextButton(
                    onPressed: _busy ? null : _pickCover,
                    child: const AppText('选择图片'),
                  ),
                  if (_coverPath != null) ...[
                    const SizedBox(width: 8),
                    GlassTextButton(
                      onPressed: _busy ? null : () => setState(() => _coverPath = null),
                      child: const AppText('清除'),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  static String _stemOf(String path) {
    final base = path.replaceAll('\\', '/').split('/').last;
    return base.replaceFirst(RegExp(r'\.(epub|txt)$', caseSensitive: false), '');
  }

  static String _safeFileName(String title) {
    final stem = title.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final safe = stem.isEmpty
        ? 'dbooks'
        : stem.length > 120
        ? stem.substring(0, 120)
        : stem;
    return '$safe.epub';
  }

  static Future<String?> _downloadsDirectory() async {
    try {
      final dir = await getDownloadsDirectory();
      if (dir != null) return dir.path;
    } catch (_) {}
    final profile = Platform.environment['USERPROFILE'];
    return profile == null || profile.isEmpty ? null : '$profile\\Downloads';
  }

  /// 把成品复制到「下载」目录，同名文件自动加序号，避免覆盖旧文件。
  static Future<String?> _copyToDownloads(String source, String title) async {
    final dirPath = await _downloadsDirectory();
    if (dirPath == null) return null;
    final dir = Directory(dirPath);
    if (!await dir.exists()) await dir.create(recursive: true);
    final name = _safeFileName(title);
    final stem = name.substring(0, name.length - 5);
    var target = File('${dir.path}/$name');
    var suffix = 2;
    while (await target.exists()) {
      target = File('${dir.path}/$stem ($suffix).epub');
      suffix++;
    }
    await File(source).copy(target.path);
    return target.path;
  }
}
