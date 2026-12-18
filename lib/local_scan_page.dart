import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_interactions.dart';
import 'app_ui.dart';
import 'book_documents.dart';

/// 独立的扫描入口页。
///
/// 所有回调参数设计为宽松类型，接受调用方的实际签名（local_book_importer.dart）：
/// - [progress] 接受 `(int, int)? Function()` 或 `({int done, int total}) Function()`
/// - [result] 接受 `LocalScanResult? Function()` 或 `BookScanSnapshot? Function()`
/// - [onScan] 接受 `Future<void> Function(BookScanSnapshot)` 或类似形式
class LocalScanPage extends StatefulWidget {
  const LocalScanPage({
    super.key,
    required this.documents,
    required this.changes,
    required this.isBusy,
    required this.progress,
    required this.result,
    required this.failure,
    required this.onScan,
  });
  final dynamic documents;
  final dynamic changes;
  final bool Function() isBusy;
  final dynamic progress; // 返回 (int, int)? 或 record
  final dynamic result; // 返回 LocalScanResult? 或 BookScanSnapshot?
  final String? Function() failure;
  final dynamic onScan; // 接受 BookScanSnapshot

  @override
  State<LocalScanPage> createState() => _LocalScanPageState();
}

class _LocalScanPageState extends State<LocalScanPage> {
  BookScanFolder? _folder;
  bool _folderLoaded = false;
  bool _changing = false;
  bool _importing = false;
  Future<dynamic>? _snapshotFuture;

  dynamic get _documents => widget.documents;

  @override
  void initState() {
    super.initState();
    _loadFolder();
  }

  Future<void> _loadFolder() async {
    BookScanFolder? folder;
    try {
      folder = await _documents.scanFolderInfo() as BookScanFolder?;
    } catch (_) {
      folder = null;
    }
    if (!mounted) return;
    setState(() {
      _folder = folder;
      _folderLoaded = true;
      _snapshotFuture = folder != null && folder.readable
          ? _documents.scanBooks() as Future<dynamic>
          : null;
    });
  }

  Future<void> _chooseFolder() async {
    if (_changing) return;
    setState(() => _changing = true);
    try {
      await _documents.selectScanFolder();
      await _loadFolder();
    } catch (_) {
      /* Revoked grants surface through the folder state below. */
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  Future<void> _chooseAllStorage() async {
    if (_changing) return;
    setState(() => _changing = true);
    try {
      await _documents.selectAllScan();
      await _loadFolder();
    } catch (_) {
      /* Denied permissions keep the previous folder. */
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  Future<void> _disconnect() async {
    if (_changing) return;
    setState(() => _changing = true);
    try {
      await _documents.disconnectScanFolder();
      await _loadFolder();
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  Future<void> _setAutomatic(bool value) async {
    setState(() {
      _folder = BookScanFolder(
        name: _folder!.name,
        automatic: value,
        readable: _folder!.readable,
        allStorage: _folder!.allStorage,
      );
    });
    try {
      await _documents.setScanAutomatic(value);
    } catch (_) {
      await _loadFolder();
    }
  }

  void _rescan() {
    setState(() => _snapshotFuture = _documents.scanBooks());
  }

  Widget _results(BuildContext context) => FutureBuilder<dynamic>(
    future: _snapshotFuture,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 32),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      if (snapshot.hasError) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: AppText(
            '扫描失败：${snapshot.error}',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        );
      }
      final data = snapshot.data;
      if (data == null) return const SizedBox.shrink();
      final books = (data as dynamic).books as List? ?? const [];
      final total = (data as dynamic).total as int? ?? books.length;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ArchiveSection(
            title: '目录内容',
            code: 'LOCAL / SCAN RESULTS',
            subtitle: '共 ${books.length} 本，总计 $total',
          ),
          const SizedBox(height: 12),
          for (final book in books)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ContentPanel(
                child: AppText(
                  (book as dynamic).name as String? ?? '',
                  maxLines: 1,
                ),
              ),
            ),
          const SizedBox(height: 12),
          GlassPillButton(
            icon: CupertinoIcons.arrow_clockwise,
            label: '重新扫描',
            onPressed: _rescan,
          ),
          const SizedBox(height: 10),
          if (_importing) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 10),
            AppText(
              '正在导入 ${books.length} 本，请勿退出…',
              style: const TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 10),
          ],
          GlassPillButton(
            icon: CupertinoIcons.doc_text,
            label: _importing ? '正在导入…' : '开始导入 ${books.length} 本',
            onPressed: books.isEmpty || _importing
                ? null
                : () async {
                    setState(() => _importing = true);
                    try {
                      await widget.onScan(context);
                    } finally {
                      if (mounted) {
                        setState(() => _importing = false);
                        _rescan();
                      }
                    }
                  },
          ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final folder = _folder;
    final scopeDetail = folder == null
        ? '选择书籍所在的文件夹后即可批量扫描与导入。'
        : '${folder.allStorage ? '全部共享存储' : '指定文件夹'} · '
              '${folder.automatic ? '进入时自动扫描' : '仅手动扫描'}'
              '${folder.readable ? '' : ' · 授权已失效，请重新选择'}';
    return Scaffold(
      body: Atmosphere(
        child: GlassHeaderLayout(
      header: ArchiveHeaderBar(
        leading: GlassIconButton(
          icon: CupertinoIcons.back,
          label: '返回',
          onPressed: () => Navigator.pop(context),
        ),
        title: const ArchiveRouteTitle(
          title: '扫描目录',
          code: 'LOCAL / SCAN DIRECTORY',
        ),
      ),
      body: !_folderLoaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: EdgeInsets.fromLTRB(
                24,
                MediaQuery.paddingOf(context).top +
                    FrostedHeader.toolbarHeight +
                    24,
                24,
                MediaQuery.paddingOf(context).bottom + 120,
              ),
              children: [
                ArchiveSection(
                  title: '扫描范围',
                  code: 'LOCAL / SCAN FOLDER',
                  subtitle: folder == null ? '尚未选择扫描目录' : folder.name,
                ),
                const SizedBox(height: 12),
                ContentPanel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppText(
                        folder == null ? '未选择目录' : folder.name,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      AppText(
                        scopeDetail,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.6,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (folder != null) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            const Expanded(
                              child: AppText(
                                '进入时自动扫描',
                                style: TextStyle(fontSize: 14),
                              ),
                            ),
                            Switch.adaptive(
                              value: folder.automatic,
                              onChanged: _changing ? null : _setAutomatic,
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                GlassPillButton(
                  icon: CupertinoIcons.folder_open,
                  label: _changing ? '正在选择…' : '选择文件夹',
                  onPressed: _changing ? null : _chooseFolder,
                ),
                const SizedBox(height: 10),
                GlassPillButton(
                  icon: CupertinoIcons.device_phone_portrait,
                  label: '使用全部共享存储',
                  onPressed: _changing ? null : _chooseAllStorage,
                ),
                if (folder != null) ...[
                  const SizedBox(height: 10),
                  GlassPillButton(
                    icon: CupertinoIcons.xmark_circle,
                    label: '断开扫描目录',
                    onPressed: _changing ? null : _disconnect,
                  ),
                ],
                const SizedBox(height: 26),
                if (folder == null || !folder.readable)
                  const ContentPanel(
                    child: AppText('请先选择要扫描的书籍文件夹，或授权全部共享存储。'),
                  )
                else
                  _results(context),
              ],
            ),
        ),
      ),
    );
  }
}
