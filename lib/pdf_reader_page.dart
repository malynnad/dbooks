import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import 'catalog.dart';
import 'library_state.dart';
import 'reader_fullscreen.dart';
import 'reader_preferences.dart';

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
  static const _background = Color(0xFFFAF8F3);

  final _controller = PdfViewerController();
  int _page = 1;
  int _pageCount = 0;
  bool _ready = false;
  bool _scrubbing = false;
  late final int _initialPage;
  double _restoreFraction = 0;
  Timer? _saveTimer;
  final _fullscreen = ReaderFullscreen();
  bool _chromeVisible = true;
  Offset? _pointer;
  Timer? _chromeTimer;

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
    _scheduleChromeHide();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _chromeTimer?.cancel();
    _persist();
    unawaited(_fullscreen.restore());
    super.dispose();
  }

  /// Reader chrome (progress pill + float buttons) fades out after the pointer
  /// rests, so a two-page spread is never covered while reading.
  bool get _pointerOverChrome {
    final pointer = _pointer;
    final size = context.size;
    if (pointer == null || size == null) return false;
    return pointer.dx >= size.width - 300 && pointer.dy >= size.height - 170;
  }

  void _scheduleChromeHide() {
    _chromeTimer?.cancel();
    if (_pointerOverChrome) return;
    _chromeTimer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted) setState(() => _chromeVisible = false);
    });
  }

  void _showChrome(Offset position) {
    _pointer = position;
    _chromeTimer?.cancel();
    if (!_chromeVisible) setState(() => _chromeVisible = true);
    _scheduleChromeHide();
  }

  bool get _doublePages {
    if (!mounted) return false;
    return switch (widget.state.readerSpread) {
      ReaderSpread.single => false,
      ReaderSpread.double => true,
      ReaderSpread.auto =>
        MediaQuery.sizeOf(context).width >= readerAutoSpreadMinWidth,
    };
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

  /// Moves one reading unit: a page in single-page mode, a spread in
  /// two-page mode (page 1 is alone, then pages pair as 2-3, 4-5, ...).
  void _turnPage(int direction) {
    if (!_ready || _pageCount <= 0) return;
    final page = _page;
    if (!_doublePages) {
      _goToPage(page + direction);
      return;
    }
    final target = direction > 0
        ? (page <= 1 ? 2 : (page.isEven ? page + 2 : page + 1))
        : (page <= 3 ? 1 : (page.isEven ? page - 2 : page - 1));
    _goToPage(target);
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
      _turnPage(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowLeft ||
        (key == LogicalKeyboardKey.space && shift)) {
      _turnPage(-1);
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
        child: MouseRegion(
          onHover: (event) => _showChrome(event.localPosition),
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
                  pageDropShadow: BoxShadow(
                    color: Colors.black.withValues(alpha: .14),
                    blurRadius: 12,
                    offset: const Offset(0, 3),
                  ),
                  layoutStrategy: _doublePages
                      ? const FacingPagesLayout(
                          // Two pages side by side: page 1 alone as the cover,
                          // then pairs 2-3, 4-5, ...
                          fitMode: PdfFitMode.fit,
                          margin: 12,
                          coverPage: true,
                          singlePagesFillAvailableWidth: true,
                        )
                      : const SequentialPagesLayout(
                          // Fit the whole page instead of filling the width.
                          // This is the smallest useful zoom stop ("一页完整显示").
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
                      _turnPage(1);
                      return true;
                    }
                    if (key == LogicalKeyboardKey.arrowLeft ||
                        key == LogicalKeyboardKey.arrowUp ||
                        key == LogicalKeyboardKey.pageUp) {
                      _turnPage(-1);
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
                // Sits above the bottom-right float controls (38px + 12px gap).
                bottom: bottomInset + 12 + 38 + 10,
                child: IgnorePointer(
                  ignoring: !_chromeVisible,
                  child: AnimatedOpacity(
                    opacity: _chromeVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 200),
                    child: Container(
                  width: 176,
                  padding: const EdgeInsets.fromLTRB(8, 2, 8, 5),
                  decoration: BoxDecoration(
                    // Keep in sync with #reader-progress in reader.html so the
                    // PDF and foliate readers share the same chrome.
                    color: const Color(0xFFF4F0E8).withValues(alpha: .58),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: Colors.black.withValues(alpha: .06),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: 32,
                        child: SliderTheme(
                          data: SliderThemeData(
                            activeTrackColor: const Color(0xFF2B2723),
                            inactiveTrackColor: Colors.black.withValues(
                              alpha: .14,
                            ),
                            thumbColor: const Color(0xFF2B2723),
                            overlayColor: Colors.black.withValues(alpha: .08),
                            trackHeight: 2.5,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 5.5,
                            ),
                          ),
                          child: Slider(
                            value: _page.clamp(1, _pageCount).toDouble(),
                            min: 1,
                            max: _pageCount.toDouble(),
                            divisions: _pageCount > 1 ? _pageCount - 1 : null,
                            onChanged: (value) {
                              _chromeTimer?.cancel();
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
                              _scheduleChromeHide();
                            },
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: _showPageJumpDialog,
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Text(
                            '$_page / $_pageCount  ·  ${((_page - 1) / math.max(1, _pageCount - 1) * 100).round()}%',
                            style: TextStyle(
                              color: const Color(
                                0xFF2B2723,
                              ).withValues(alpha: .86),
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                  ),
                ),
              ),
            ReaderFloatControls(
              fullscreen: _fullscreen,
              onBack: () => Navigator.maybePop(context),
              visible: _chromeVisible,
              extra: [
                _OverlayButton(
                  icon: Icons.remove,
                  label: '缩小',
                  onTap: _ready ? () => unawaited(_controller.zoomDown()) : null,
                ),
                _OverlayButton(
                  icon: Icons.add,
                  label: '放大',
                  onTap: _ready ? () => unawaited(_controller.zoomUp()) : null,
                ),
              ],
            ),
          ],
          ),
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
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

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
            padding: const EdgeInsets.all(10),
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
