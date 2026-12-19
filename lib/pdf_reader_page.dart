import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import 'catalog.dart';
import 'library_state.dart';
import 'reader_fullscreen.dart';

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
  bool _scrubbing = false;
  late final int _initialPage;
  double _restoreFraction = 0;
  Timer? _saveTimer;
  final _fullscreen = ReaderFullscreen();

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
    unawaited(_fullscreen.restore());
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
    if (_scrubbing) return;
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
      // Pin the opening zoom to the page-fit scale rather than pdfrx's
      // width-fill default. alternativeFitScale is the fit-page scale of the
      // current spread; fall back to the viewer's minimum when unavailable.
      final fit = _controller.alternativeFitScale ?? 0;
      if (fit > 0) {
        unawaited(
          _controller.setZoom(Offset.zero, fit, duration: Duration.zero),
        );
      }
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

  Future<void> _showPageJumpDialog() async {
    if (!_ready || _pageCount <= 0 || !mounted) return;
    final controller = TextEditingController(text: '$_page');
    final target = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF242424),
        title: const Text('跳转页面', style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            labelText: '页码（1 - $_pageCount）',
            labelStyle: const TextStyle(color: Colors.white70),
            enabledBorder: const UnderlineInputBorder(
              borderSide: BorderSide(color: Colors.white54),
            ),
          ),
          onSubmitted: (_) => Navigator.of(dialogContext).pop(
            int.tryParse(controller.text),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(
              int.tryParse(controller.text),
            ),
            child: const Text('前往'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (target != null && mounted) _goToPage(target);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (key == LogicalKeyboardKey.keyF) {
      unawaited(_fullscreen.toggle());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (_fullscreen.enabled) {
        unawaited(_fullscreen.set(false));
      } else {
        Navigator.maybePop(context);
      }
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
                    // Fit the whole page instead of filling the width. This is
                    // the smallest useful zoom stop ("一页完整显示").
                    fitMode: PdfFitMode.fit,
                    margin: 12,
                    spacing: 12,
                  ),
                  enableKeyboardNavigation: false,
                  onViewerReady: _onViewerReady,
                  onPageChanged: _onPageChanged,
                  // pdfrx's own focus node swallows arrow keys to pan the
                  // page. Intercept them here so arrows and page keys turn
                  // pages, while other keys still bubble to the outer Focus.
                  onKey: (params, key, isRealKeyPress) {
                    if (key == LogicalKeyboardKey.arrowRight ||
                        key == LogicalKeyboardKey.arrowDown ||
                        key == LogicalKeyboardKey.pageDown) {
                      _goToPage(_page + 1);
                      return true;
                    }
                    if (key == LogicalKeyboardKey.arrowLeft ||
                        key == LogicalKeyboardKey.arrowUp ||
                        key == LogicalKeyboardKey.pageUp) {
                      _goToPage(_page - 1);
                      return true;
                    }
                    if (key == LogicalKeyboardKey.home) {
                      _goToPage(1);
                      return true;
                    }
                    if (key == LogicalKeyboardKey.end) {
                      _goToPage(_pageCount);
                      return true;
                    }
                    return null;
                  },
                  scrollByMouseWheel: 0.35,
                ),
              ),
            ),
            if (_ready && _pageCount > 0)
              Positioned(
                right: 16,
                // Sits above the bottom-right float controls (44px tall).
                bottom: bottomInset + 16 + 44 + 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    // Light paper surface so the bar stays legible over the
                    // dark reader background instead of a black-on-black pill.
                    color: const Color(0xFFF4F0E8).withValues(alpha: .94),
                    borderRadius: BorderRadius.circular(26),
                    border: Border.all(
                      color: Colors.black.withValues(alpha: .08),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: .28),
                        blurRadius: 14,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _OverlayButton(
                        icon: CupertinoIcons.chevron_left,
                        label: '上一页',
                        light: true,
                        padding: const EdgeInsets.all(8),
                        onTap: _page > 1 ? () => _goToPage(_page - 1) : null,
                      ),
                      SizedBox(
                        width: 180,
                        child: SliderTheme(
                          data: SliderThemeData(
                            activeTrackColor: const Color(0xFF2B2723),
                            inactiveTrackColor: Colors.black.withValues(
                              alpha: .16,
                            ),
                            thumbColor: const Color(0xFF2B2723),
                            overlayColor: Colors.black.withValues(alpha: .08),
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6,
                            ),
                          ),
                          child: Slider(
                            value: _page.clamp(1, _pageCount).toDouble(),
                            min: 1,
                            max: _pageCount.toDouble(),
                            divisions: _pageCount > 1 ? _pageCount - 1 : null,
                            onChanged: (value) {
                              final page = value.round();
                              _scrubbing = true;
                              if (page == _page) return;
                              setState(() => _page = page);
                              unawaited(
                                _controller.goToPage(
                                  pageNumber: page,
                                  duration: Duration.zero,
                                ),
                              );
                            },
                            onChangeEnd: (value) {
                              _scrubbing = false;
                              final page = value.round().clamp(1, _pageCount);
                              unawaited(_controller.goToPage(pageNumber: page));
                              _scheduleSave();
                            },
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: _showPageJumpDialog,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Text(
                            '$_page / $_pageCount',
                            style: const TextStyle(
                              color: Color(0xFF2B2723),
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                      _OverlayButton(
                        icon: CupertinoIcons.chevron_right,
                        label: '下一页',
                        light: true,
                        padding: const EdgeInsets.all(8),
                        onTap: _page < _pageCount
                            ? () => _goToPage(_page + 1)
                            : null,
                      ),
                    ],
                  ),
                ),
              ),
            ReaderFloatControls(
              fullscreen: _fullscreen,
              onBack: () => Navigator.maybePop(context),
              extra: [
                _OverlayButton(
                  icon: CupertinoIcons.minus,
                  label: '缩小',
                  onTap: _ready ? () => unawaited(_controller.zoomDown()) : null,
                ),
                _OverlayButton(
                  icon: CupertinoIcons.plus,
                  label: '放大',
                  onTap: _ready ? () => unawaited(_controller.zoomUp()) : null,
                ),
              ],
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
    this.light = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final EdgeInsets padding;

  /// Dark glyph on a light surface, used by the paper-toned progress bar.
  final bool light;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final foreground = light ? const Color(0xFF2B2723) : Colors.white;
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: light
            ? Colors.black.withValues(alpha: enabled ? .06 : 0)
            : Colors.black.withValues(alpha: enabled ? .42 : .2),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: padding,
            child: Icon(
              icon,
              size: 18,
              color: foreground.withValues(alpha: enabled ? .94 : .32),
            ),
          ),
        ),
      ),
    );
  }
}
