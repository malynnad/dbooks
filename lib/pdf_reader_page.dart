import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import 'catalog.dart';
import 'library_state.dart';

/// Builds a directory for a PDF: outline titles when the document carries
/// them, otherwise one entry per page ("第 001 页" ...). The index of each
/// returned title corresponds to the zero-based page number.
Future<List<String>> loadPdfDirectoryTitles(String path) async {
  final document = await PdfDocument.openFile(path);
  try {
    final count = document.pages.length;
    if (count <= 0) return const [];
    final titles = List<String?>.filled(count, null);
    try {
      final outline = await document.loadOutline();
      void visit(List<PdfOutlineNode> nodes) {
        for (final node in nodes) {
          final title = node.title.trim();
          final page = node.dest?.pageNumber;
          if (title.isNotEmpty && page != null && page >= 1 && page <= count) {
            titles[page - 1] ??= title;
          }
          visit(node.children);
        }
      }

      visit(outline);
    } catch (_) {
      // Documents without a usable outline still get a page directory.
    }
    return [
      for (var i = 0; i < count; i++)
        titles[i] ?? '第 ${(i + 1).toString().padLeft(3, '0')} 页',
    ];
  } finally {
    await document.dispose();
  }
}

/// Native PDF reader for Windows.
///
/// Opens the stored PDF original directly through pdfrx/PDFium and renders
/// only the visible pages on demand. Large files are never converted to
/// images or held in memory as a whole, so opening a book is just a file
/// read rather than a full-document render pass.
class PdfReaderPage extends StatefulWidget {
  const PdfReaderPage({
    super.key,
    required this.novel,
    required this.state,
    required this.path,
    this.initialChapter,
  });

  final Novel novel;
  final LibraryState state;
  final String path;

  /// Zero-based page index chosen in the detail directory. When null the
  /// reader restores the saved reading position.
  final int? initialChapter;

  @override
  State<PdfReaderPage> createState() => _PdfReaderPageState();
}

class _PdfReaderPageState extends State<PdfReaderPage> {
  static const _background = Color(0xFF171717);

  final _controller = PdfViewerController();
  int _page = 1;
  int _pageCount = 0;
  bool _ready = false;
  late final int _initialPage;
  double _restoreFraction = 0;
  Timer? _saveTimer;

  @override
  void initState() {
    super.initState();
    unawaited(widget.state.rememberNovel(widget.novel));
    final position = widget.state.positionFor(widget.novel.id);
    final storedPage = position?.paragraphIndex;
    final chosen = widget.initialChapter;
    if (chosen != null && chosen >= 0) {
      _initialPage = chosen + 1;
    } else if (storedPage != null) {
      _initialPage = storedPage + 1;
    } else {
      _initialPage = 1;
      _restoreFraction = position?.fraction ?? 0;
    }
    _page = _initialPage;
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _persist();
    super.dispose();
  }

  void _persist() {
    if (!_ready || _pageCount <= 0) return;
    final chapters = widget.novel.chapters;
    final chapter = chapters.isEmpty
        ? 0
        : (_page - 1).clamp(0, chapters.length - 1);
    final maximum = math.max(1, _pageCount - 1);
    final offset = (_page - 1).clamp(0, maximum).toDouble();
    unawaited(
      widget.state.savePosition(
        novel: widget.novel,
        chapter: chapter,
        offset: offset,
        maximum: maximum.toDouble(),
        width: 1,
        paragraphIndex: _page - 1,
        paragraphFraction: _pageCount > 1 ? offset / maximum : 0,
        contentRevision: 'pdf-v1',
      ),
    );
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 350), _persist);
  }

  void _onPageChanged(int? pageNumber) {
    if (pageNumber == null || pageNumber == _page) return;
    if (!mounted) {
      _page = pageNumber;
      return;
    }
    setState(() => _page = pageNumber);
    _scheduleSave();
  }

  void _onViewerReady(PdfDocument document, PdfViewerController controller) {
    final count = document.pages.length;
    if (count <= 0) return;
    var target = _initialPage;
    if (target <= 1 && _restoreFraction > 0 && _restoreFraction < 1 && count > 1) {
      target = (_restoreFraction * (count - 1)).round() + 1;
    }
    target = target.clamp(1, count);
    if (!mounted) return;
    setState(() {
      _pageCount = count;
      _page = target;
      _ready = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (target != _initialPage) {
        unawaited(
          _controller.goToPage(pageNumber: target, duration: Duration.zero),
        );
      }
      _persist();
    });
  }

  void _goToPage(int page) {
    if (!_ready || _pageCount <= 0) return;
    final target = page.clamp(1, _pageCount);
    if (target == _page) return;
    unawaited(_controller.goToPage(pageNumber: target));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (key == LogicalKeyboardKey.escape) {
      Navigator.maybePop(context);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowRight ||
        (key == LogicalKeyboardKey.space && !shift)) {
      _goToPage(_page + 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowLeft ||
        (key == LogicalKeyboardKey.space && shift)) {
      _goToPage(_page - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.home) {
      _goToPage(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.end) {
      _goToPage(_pageCount);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.add ||
        key == LogicalKeyboardKey.numpadAdd) {
      if (_ready) unawaited(_controller.zoomUp());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.numpadSubtract) {
      if (_ready) unawaited(_controller.zoomDown());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Scaffold(
      backgroundColor: _background,
      body: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(
          children: [
            Positioned.fill(
              child: PdfViewer.file(
                widget.path,
                controller: _controller,
                initialPageNumber: _initialPage,
                key: ValueKey(('pdf-viewer', widget.novel.id)),
                params: PdfViewerParams(
                  backgroundColor: _background,
                  layoutStrategy: const SequentialPagesLayout(
                    fitMode: PdfFitMode.fill,
                    margin: 12,
                    spacing: 12,
                  ),
                  enableKeyboardNavigation: false,
                  onViewerReady: _onViewerReady,
                  onPageChanged: _onPageChanged,
                  scrollByMouseWheel: 0.35,
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: IgnorePointer(
                ignoring: false,
                child: Container(
                  padding: EdgeInsets.fromLTRB(
                    12,
                    topInset + 8,
                    14,
                    26,
                  ),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: .72),
                        Colors.black.withValues(alpha: 0),
                      ],
                    ),
                  ),
                  child: Row(
                    children: [
                      _OverlayButton(
                        icon: CupertinoIcons.chevron_back,
                        label: '返回',
                        onTap: () => Navigator.maybePop(context),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          widget.novel.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      _OverlayButton(
                        icon: CupertinoIcons.minus,
                        label: '缩小',
                        onTap: _ready ? () => unawaited(_controller.zoomDown()) : null,
                      ),
                      const SizedBox(width: 6),
                      _OverlayButton(
                        icon: CupertinoIcons.plus,
                        label: '放大',
                        onTap: _ready ? () => unawaited(_controller.zoomUp()) : null,
                      ),
                      const SizedBox(width: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .42),
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Text(
                          _pageCount > 0 ? '$_page / $_pageCount' : '$_page / …',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (_ready && _pageCount > 0)
              Positioned(
                left: 0,
                right: 0,
                bottom: bottomInset + 16,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: .62),
                      borderRadius: BorderRadius.circular(26),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: .08),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _OverlayButton(
                          icon: CupertinoIcons.chevron_left,
                          label: '上一页',
                          padding: const EdgeInsets.all(8),
                          onTap: _page > 1 ? () => _goToPage(_page - 1) : null,
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Text(
                            '$_page / $_pageCount',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        _OverlayButton(
                          icon: CupertinoIcons.chevron_right,
                          label: '下一页',
                          padding: const EdgeInsets.all(8),
                          onTap: _page < _pageCount
                              ? () => _goToPage(_page + 1)
                              : null,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _OverlayButton extends StatelessWidget {
  const _OverlayButton({
    required this.icon,
    required this.label,
    this.onTap,
    this.padding = const EdgeInsets.all(9),
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: Colors.black.withValues(alpha: enabled ? .42 : .2),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: padding,
            child: Icon(
              icon,
              size: 18,
              color: Colors.white.withValues(alpha: enabled ? .94 : .35),
            ),
          ),
        ),
      ),
    );
  }
}
