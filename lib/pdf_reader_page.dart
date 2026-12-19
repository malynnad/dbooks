import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import 'catalog.dart';
import 'library_state.dart';
import 'reader_fullscreen.dart';
import 'reader_preferences.dart';
import 'reader_volumes.dart';
import 'window_chrome.dart';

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
    this.volumes = const [],
    this.initialVolume = 0,
    this.initialChapter,
    this.chapterOffset = 0,
  });

  final Novel novel;
  final LibraryState state;
  final String path;

  /// Every readable volume of a merged series in reading order. Empty for a
  /// standalone PDF, which then behaves as a single volume at [path].
  final List<ReaderVolume> volumes;

  /// Index of the volume to display first inside [volumes].
  final int initialVolume;

  /// Index of this volume's chapter inside a merged series' combined chapter
  /// list. Zero for standalone PDFs.
  final int chapterOffset;

  /// Zero-based page index chosen in the detail directory. When null the
  /// reader restores the saved reading position.
  final int? initialChapter;

  @override
  State<PdfReaderPage> createState() => _PdfReaderPageState();
}

class _PdfReaderPageState extends State<PdfReaderPage> {
  static const _background = Color(0xFFFAF8F3);

  PdfViewerController _controller = PdfViewerController();
  late final List<ReaderVolume> _volumes = widget.volumes.isNotEmpty
      ? widget.volumes
      : [
          ReaderVolume(
            path: widget.path,
            title: widget.novel.title,
            chapterOffset: widget.chapterOffset,
            chapterCount: 1,
          ),
        ];
  late int _volumeIndex = widget.volumes.isEmpty
      ? 0
      : widget.initialVolume.clamp(0, _volumes.length - 1);
  int _page = 1;
  int _pageCount = 0;
  bool _ready = false;
  bool _scrubbing = false;

  /// 1-based page to show once the current volume's document is ready.
  /// A value below 1 opens the last page (used when stepping back into the
  /// previous volume of a merged series).
  int _pendingPage = 1;
  double _restoreFraction = 0;
  Timer? _saveTimer;
  final _fullscreen = ReaderFullscreen();
  bool _topVisible = false;
  bool _settingsOpen = false;
  Timer? _topTimer;

  @override
  void initState() {
    super.initState();
    unawaited(WindowChrome.setReaderMode(true));
    unawaited(widget.state.rememberNovel(widget.novel));
    final position = widget.state.positionFor(widget.novel.id);
    final volume = _volumes[_volumeIndex];
    final storedPage = position != null &&
            position.chapter == volume.chapterOffset
        ? position.paragraphIndex
        : null;
    final chosen = widget.initialChapter;
    if (chosen != null && chosen >= 0) {
      _pendingPage = chosen + 1;
    } else if (storedPage != null) {
      _pendingPage = storedPage + 1;
    } else {
      _pendingPage = 1;
      _restoreFraction = position != null &&
              position.chapter == volume.chapterOffset
          ? position.fraction
          : 0;
    }
    _page = _pendingPage < 1 ? 1 : _pendingPage;
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _topTimer?.cancel();
    _persist();
    unawaited(
      _fullscreen.restore().whenComplete(
        () => WindowChrome.setReaderMode(false),
      ),
    );
    super.dispose();
  }

  /// The top toolbar stays hidden during reading and slides in only when the
  /// pointer approaches the top edge, matching the foliate reader.
  void _onHover(Offset position) {
    if (_settingsOpen) return;
    if (position.dy <= 64) {
      _topTimer?.cancel();
      if (!_topVisible) setState(() => _topVisible = true);
      return;
    }
    if (_topVisible && position.dy > 80) _scheduleTopHide();
  }

  void _scheduleTopHide() {
    if (_settingsOpen) return;
    _topTimer?.cancel();
    _topTimer = Timer(const Duration(milliseconds: 220), () {
      if (mounted && !_settingsOpen) setState(() => _topVisible = false);
    });
  }

  /// Mirrors the in-page settings panel of reader.html: a compact card below
  /// the top bar that stays open until the user clicks outside or presses Esc.
  void _toggleSettings() {
    _topTimer?.cancel();
    setState(() {
      _settingsOpen = !_settingsOpen;
      if (_settingsOpen) _topVisible = true;
    });
  }

  void _closeSettings() {
    if (!_settingsOpen) return;
    setState(() => _settingsOpen = false);
    _scheduleTopHide();
  }

  void _toggleSpread() {
    unawaited(
      widget.state.setReaderSpread(
        _doublePages ? ReaderSpread.single : ReaderSpread.double,
      ),
    );
    setState(() {});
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
        : _volumes[_volumeIndex].chapterOffset.clamp(0, chapters.length - 1);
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
    final requested = _pendingPage < 1 ? 1 : _pendingPage;
    var target = _pendingPage;
    if (target < 1) {
      target = count;
    } else if (target <= 1 &&
        _restoreFraction > 0 &&
        _restoreFraction < 1 &&
        count > 1) {
      target = (_restoreFraction * (count - 1)).round() + 1;
    }
    _restoreFraction = 0;
    target = target.clamp(1, count);
    if (!mounted) return;
    setState(() {
      _pageCount = count;
      _page = target;
      _ready = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(controller, _controller)) return;
      // Pin the opening zoom to the page-fit scale rather than pdfrx's
      // width-fill default. alternativeFitScale is the fit-page scale of the
      // current spread; fall back to the viewer's minimum when unavailable.
      final fit = _controller.alternativeFitScale ?? 0;
      if (fit > 0) {
        unawaited(
          _controller.setZoom(Offset.zero, fit, duration: Duration.zero),
        );
      }
      if (target != requested) {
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

  /// Loads another volume of a merged series into the same reader. [page] is
  /// the 1-based page to land on, or a value below 1 for the last page.
  void _switchVolume(int index, {required int page}) {
    if (index < 0 || index >= _volumes.length || index == _volumeIndex) return;
    _saveTimer?.cancel();
    setState(() {
      _volumeIndex = index;
      _controller = PdfViewerController();
      _ready = false;
      _pageCount = 0;
      _pendingPage = page;
      _page = page < 1 ? 1 : page;
      _restoreFraction = 0;
      _settingsOpen = false;
    });
  }

  /// Moves one reading unit: a page in single-page mode, a spread in
  /// two-page mode (page 1 is alone, then pages pair as 2-3, 4-5, ...).
  /// Stepping past either end continues into the neighbouring volume.
  void _turnPage(int direction) {
    if (!_ready || _pageCount <= 0) return;
    final page = _page;
    if (direction > 0 && page >= _pageCount) {
      _switchVolume(_volumeIndex + 1, page: 1);
      return;
    }
    if (direction < 0 && page <= 1) {
      _switchVolume(_volumeIndex - 1, page: -1);
      return;
    }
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
      if (_settingsOpen) {
        _closeSettings();
      } else if (_fullscreen.enabled) {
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
    return Scaffold(
      backgroundColor: _background,
      body: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: MouseRegion(
          onHover: (event) => _onHover(event.localPosition),
          onExit: (_) => _scheduleTopHide(),
          child: Stack(
          children: [
            Positioned.fill(
              child: PdfViewer.file(
                _volumes[_volumeIndex].path,
                controller: _controller,
                initialPageNumber: _pendingPage < 1 ? 1 : _pendingPage,
                key: ValueKey(('pdf-viewer', widget.novel.id, _volumeIndex)),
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
            if (_settingsOpen)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _closeSettings,
                  child: const SizedBox.expand(),
                ),
              ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(
                ignoring: !_topVisible,
                child: AnimatedSlide(
                  offset: _topVisible ? Offset.zero : const Offset(0, -1),
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  child: AnimatedOpacity(
                    opacity: _topVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: _PdfTopBar(
                      title: _volumes.length > 1
                          ? '${widget.novel.title} · ${_volumes[_volumeIndex].title}'
                          : widget.novel.title,
                      doublePages: _doublePages,
                      fullscreen: _fullscreen,
                      page: _page,
                      pageCount: _pageCount,
                      onScrub: (value) {
                        _topTimer?.cancel();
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
                      onScrubEnd: (value) {
                        _scrubbing = false;
                        final page = value.round().clamp(1, _pageCount);
                        unawaited(_controller.goToPage(pageNumber: page));
                        _scheduleSave();
                      },
                      onPageTap: () => unawaited(_showPageJumpDialog()),
                      onBack: () => Navigator.maybePop(context),
                      onZoomOut: _ready
                          ? () => unawaited(_controller.zoomDown())
                          : null,
                      onZoomIn: _ready
                          ? () => unawaited(_controller.zoomUp())
                          : null,
                      onToggleSpread: _toggleSpread,
                      onSettings: _toggleSettings,
                      onFullscreen: () => unawaited(
                        _fullscreen.toggle().then((_) {
                          if (mounted) setState(() {});
                        }),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (_settingsOpen)
              Positioned(
                top: 54,
                right: 12,
                child: _PdfSettingsPanel(
                  spread: widget.state.readerSpread,
                  onChanged: (spread) => unawaited(
                    widget.state.setReaderSpread(spread).then((_) {
                      if (mounted) setState(() {});
                    }),
                  ),
                ),
              ),
          ],
          ),
        ),
      ),
    );
  }
}

/// Auto-hiding top toolbar for the PDF reader. Mirrors the top bar inside
/// reader.html (same height, spacing, glyphs and progress styles) so both
/// readers feel like one product.
class _PdfTopBar extends StatelessWidget {
  const _PdfTopBar({
    required this.title,
    required this.doublePages,
    required this.fullscreen,
    required this.page,
    required this.pageCount,
    required this.onScrub,
    required this.onScrubEnd,
    required this.onPageTap,
    required this.onBack,
    required this.onZoomOut,
    required this.onZoomIn,
    required this.onToggleSpread,
    required this.onSettings,
    required this.onFullscreen,
  });

  final String title;
  final bool doublePages;
  final ReaderFullscreen fullscreen;
  final int page;
  final int pageCount;
  final ValueChanged<double> onScrub;
  final ValueChanged<double> onScrubEnd;
  final VoidCallback onPageTap;
  final VoidCallback onBack;
  final VoidCallback? onZoomOut;
  final VoidCallback? onZoomIn;
  final VoidCallback onToggleSpread;
  final VoidCallback onSettings;
  final VoidCallback onFullscreen;

  @override
  Widget build(BuildContext context) {
    final total = math.max(1, pageCount);
    final current = page.clamp(1, total);
    final percent = total <= 1
        ? 0
        : ((current - 1) / (total - 1) * 100).round();
    final canScrub = pageCount > 1;
    return Material(
      color: const Color(0xFFFAF8F3).withValues(alpha: .94),
      child: Container(
        height: 48,
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: Colors.black.withValues(alpha: .07)),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: .05),
              blurRadius: 10,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        child: Row(
          children: [
            const SizedBox(width: 8),
            _TopBarButton(
              glyph: _ReaderGlyphKind.back,
              label: '返回',
              onTap: onBack,
            ),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) => unawaited(WindowChrome.drag()),
                onDoubleTap: () => unawaited(WindowChrome.toggleMaximize()),
                child: Center(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFF3A3631),
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
            if (pageCount > 0) ...[
              SizedBox(
                width: 118,
                height: 28,
                child: SliderTheme(
                  data: SliderThemeData(
                    activeTrackColor: const Color(0xFF2B2723),
                    inactiveTrackColor: Colors.black.withValues(alpha: .14),
                    thumbColor: const Color(0xFF2B2723),
                    overlayColor: Colors.black.withValues(alpha: .08),
                    trackHeight: 2.5,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 5.5,
                    ),
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: 12,
                    ),
                  ),
                  child: Slider(
                    value: current.toDouble(),
                    min: 1,
                    max: total.toDouble(),
                    divisions: canScrub ? total - 1 : null,
                    onChanged: canScrub ? onScrub : null,
                    onChangeEnd: canScrub ? onScrubEnd : null,
                  ),
                ),
              ),
              GestureDetector(
                onTap: onPageTap,
                behavior: HitTestBehavior.opaque,
                child: SizedBox(
                  width: 86,
                  child: Text(
                    '$current / $total · $percent%',
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xDC2B2723),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
            ],
            _TopBarButton(
              glyph: _ReaderGlyphKind.minus,
              label: '缩小',
              onTap: onZoomOut,
            ),
            _TopBarButton(
              glyph: _ReaderGlyphKind.plus,
              label: '放大',
              onTap: onZoomIn,
            ),
            _TopBarButton(
              glyph: doublePages
                  ? _ReaderGlyphKind.bookOpen
                  : _ReaderGlyphKind.bookSingle,
              label: doublePages ? '切换为单页' : '切换为双页',
              onTap: onToggleSpread,
            ),
            _TopBarButton(
              glyph: _ReaderGlyphKind.settings,
              label: '阅读设置',
              onTap: onSettings,
            ),
            _TopBarButton(
              glyph: fullscreen.enabled
                  ? _ReaderGlyphKind.fullscreenExit
                  : _ReaderGlyphKind.fullscreen,
              label: fullscreen.enabled ? '退出全屏' : '全屏阅读',
              onTap: onFullscreen,
            ),
            const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }
}

/// In-page settings card shared visually with #settings-panel in reader.html.
class _PdfSettingsPanel extends StatelessWidget {
  const _PdfSettingsPanel({required this.spread, required this.onChanged});

  final ReaderSpread spread;
  final ValueChanged<ReaderSpread> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 272,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFAF8F3).withValues(alpha: .97),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.black.withValues(alpha: .08)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: .14),
            blurRadius: 28,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 2, bottom: 8),
            child: Text(
              '阅读设置',
              style: TextStyle(
                color: Color(0xFF2B2723),
                fontSize: 13,
                fontWeight: FontWeight.w600,
                height: 1.4,
              ),
            ),
          ),
          Row(
            children: [
              const Expanded(
                child: Text(
                  '单双页',
                  style: TextStyle(
                    color: Color(0xFF6B665E),
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final option in ReaderSpread.values) ...[
                    _SpreadChip(
                      label: switch (option) {
                        ReaderSpread.auto => '自动',
                        ReaderSpread.single => '单页',
                        ReaderSpread.double => '双页',
                      },
                      selected: option == spread,
                      onTap: () => onChanged(option),
                    ),
                    if (option != ReaderSpread.values.last)
                      const SizedBox(width: 6),
                  ],
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SpreadChip extends StatelessWidget {
  const _SpreadChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        constraints: const BoxConstraints(minWidth: 48),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF2B2723)
              : Colors.white.withValues(alpha: .6),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected
                ? const Color(0xFF2B2723)
                : Colors.black.withValues(alpha: .12),
          ),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: selected ? Colors.white : const Color(0xFF3A3631),
            fontSize: 12,
            height: 1.2,
          ),
        ),
      ),
    );
  }
}

class _TopBarButton extends StatelessWidget {
  const _TopBarButton({
    required this.glyph,
    required this.label,
    this.onTap,
  });

  final _ReaderGlyphKind glyph;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 500),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          hoverColor: Colors.black.withValues(alpha: .06),
          splashColor: Colors.black.withValues(alpha: .08),
          child: SizedBox(
            width: 34,
            height: 34,
            child: Center(
              child: _ReaderGlyph(
                glyph,
                size: 19,
                color: const Color(0xFF3A3631).withValues(alpha: enabled ? 1 : .3),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _ReaderGlyphKind {
  back,
  settings,
  fullscreen,
  fullscreenExit,
  minus,
  plus,
  bookOpen,
  bookSingle,
}

/// Line glyphs traced from the SVG icons in reader.html so the PDF toolbar
/// and the foliate toolbar render identical strokes.
class _ReaderGlyph extends StatelessWidget {
  const _ReaderGlyph(this.glyph, {required this.color, this.size = 19});

  final _ReaderGlyphKind glyph;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _ReaderGlyphPainter(glyph, color),
    );
  }
}

class _ReaderGlyphPainter extends CustomPainter {
  const _ReaderGlyphPainter(this.glyph, this.color);

  final _ReaderGlyphKind glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    switch (glyph) {
      case _ReaderGlyphKind.back:
        canvas.drawPath(
          Path()
            ..moveTo(15, 18)
            ..lineTo(9, 12)
            ..lineTo(15, 6),
          paint,
        );
      case _ReaderGlyphKind.settings:
        final path = Path()
          ..moveTo(4, 6)
          ..lineTo(14, 6)
          ..moveTo(18, 6)
          ..lineTo(20, 6)
          ..moveTo(4, 12)
          ..lineTo(8, 12)
          ..moveTo(12, 12)
          ..lineTo(20, 12)
          ..moveTo(4, 18)
          ..lineTo(16, 18)
          ..moveTo(20, 18)
          ..lineTo(20, 18);
        canvas.drawPath(path, paint);
        canvas.drawCircle(const Offset(16, 6), 2, paint);
        canvas.drawCircle(const Offset(10, 12), 2, paint);
        canvas.drawCircle(const Offset(18, 18), 2, paint);
      case _ReaderGlyphKind.fullscreen:
        canvas.drawPath(
          Path()
            ..moveTo(8, 3)
            ..lineTo(3, 3)
            ..lineTo(3, 8)
            ..moveTo(16, 3)
            ..lineTo(21, 3)
            ..lineTo(21, 8)
            ..moveTo(8, 21)
            ..lineTo(3, 21)
            ..lineTo(3, 16)
            ..moveTo(16, 21)
            ..lineTo(21, 21)
            ..lineTo(21, 16),
          paint,
        );
      case _ReaderGlyphKind.fullscreenExit:
        canvas.drawPath(
          Path()
            ..moveTo(3, 8)
            ..lineTo(8, 8)
            ..lineTo(8, 3)
            ..moveTo(21, 8)
            ..lineTo(16, 8)
            ..lineTo(16, 3)
            ..moveTo(3, 16)
            ..lineTo(8, 16)
            ..lineTo(8, 21)
            ..moveTo(21, 16)
            ..lineTo(16, 16)
            ..lineTo(16, 21),
          paint,
        );
      case _ReaderGlyphKind.minus:
        canvas.drawLine(const Offset(5, 12), const Offset(19, 12), paint);
      case _ReaderGlyphKind.plus:
        canvas.drawLine(const Offset(5, 12), const Offset(19, 12), paint);
        canvas.drawLine(const Offset(12, 5), const Offset(12, 19), paint);
      case _ReaderGlyphKind.bookOpen:
        canvas.drawPath(
          Path()
            ..moveTo(12, 6)
            ..cubicTo(10, 4.6, 7, 4.2, 4, 4.6)
            ..lineTo(4, 18)
            ..cubicTo(7, 17.6, 10, 18, 12, 19.4)
            ..cubicTo(14, 18, 17, 17.6, 20, 18)
            ..lineTo(20, 4.6)
            ..cubicTo(17, 4.2, 14, 4.6, 12, 6)
            ..close()
            ..moveTo(12, 6)
            ..lineTo(12, 19.4),
          paint,
        );
      case _ReaderGlyphKind.bookSingle:
        canvas.drawPath(
          Path()
            ..moveTo(6, 3)
            ..lineTo(14, 3)
            ..lineTo(18, 7)
            ..lineTo(18, 21)
            ..lineTo(6, 21)
            ..close()
            ..moveTo(14, 3)
            ..lineTo(14, 7)
            ..lineTo(18, 7),
          paint,
        );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ReaderGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph || oldDelegate.color != color;
}
