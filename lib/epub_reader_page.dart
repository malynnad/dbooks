import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catalog.dart';
import 'library_state.dart';
import 'reader_fullscreen.dart';
import 'reader_preferences.dart';
import 'reader_settings_popup.dart';
import 'reader_volumes.dart';
import 'window_chrome.dart';

/// Native book reader for Windows (EPUB files, TXT packaged as EPUB, Kindle
/// converted to EPUB).
///
/// Serves the stored EPUB and a bundled foliate-js reader page from a loopback
/// HTTP server, then renders it in an embedded WebView2 (Microsoft Edge)
/// control. foliate-js (native ES modules) handles parsing, pagination and CFI
/// positioning, so import never parses chapter markup for the reader.
class EpubReaderPage extends StatefulWidget {
  const EpubReaderPage({
    super.key,
    required this.novel,
    required this.state,
    required this.path,
    this.volumes = const [],
    this.initialVolume = 0,
    this.initialChapter = 0,
    this.chapterOffset = 0,
    this.resumePosition = false,
  });

  final Novel novel;
  final LibraryState state;
  final String path;

  /// Every readable volume of a merged series in reading order. Empty for a
  /// standalone book, which then behaves as a single volume at [path].
  final List<ReaderVolume> volumes;

  /// Index of the volume to display first inside [volumes].
  final int initialVolume;

  /// Zero-based spine index to display first inside the opening volume.
  final int initialChapter;

  /// Index of this volume's first chapter inside the combined chapter list of
  /// a merged series. Zero for standalone books.
  final int chapterOffset;

  /// Restores the saved in-chapter progress when opening from 继续阅读.
  /// Jumping from the directory keeps [initialChapter]'s first page instead.
  final bool resumePosition;

  @override
  State<EpubReaderPage> createState() => _EpubReaderPageState();
}

class _EpubReaderPageState extends State<EpubReaderPage>
    with WidgetsBindingObserver {
  static const _channel = MethodChannel('dbooks/webview');
  static const _background = Color(0xFF171717);

  static const _pageBackground = Color(0xFFFAF8F3);
  static const _readerModeKey = 'dbook.epub_reader.mode';
  static const _autoSpeedKey = 'dbook.epub_reader.auto_scroll_speed';

  final _regionKey = GlobalKey();
  HttpServer? _server;
  File? _fontFile;
  Map<String, Uint8List>? _assets;
  String? _hostError;
  String _progressLabel = '';
  List<int>? _lastBounds;
  bool _opening = false;
  bool _nativeHidden = false;
  bool _progressDirty = false;
  int _lastIndex = -1;
  int? _lastPage;
  double _lastPct = 0;
  String? _readerModePref;
  double? _autoSpeedPref;
  Timer? _progressTimer;
  Animation<double>? _routeAnimation;
  final _fullscreen = ReaderFullscreen();

  late final List<ReaderVolume> _volumes = widget.volumes.isNotEmpty
      ? widget.volumes
      : [
          ReaderVolume(
            path: widget.path,
            title: widget.novel.title,
            chapterOffset: widget.chapterOffset,
            chapterCount: widget.novel.chapters.length,
          ),
        ];
  late int _volumeIndex = widget.volumes.isEmpty
      ? 0
      : widget.initialVolume.clamp(0, _volumes.length - 1);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _channel.setMethodCallHandler(_onNativeMessage);
    unawaited(WindowChrome.setReaderMode(true));
    unawaited(widget.state.rememberNovel(widget.novel));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncBounds();
      unawaited(_open());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.animation;
    if (!identical(animation, _routeAnimation)) {
      _routeAnimation?.removeListener(_syncBounds);
      _routeAnimation = animation;
      _routeAnimation?.addListener(_syncBounds);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _routeAnimation?.removeListener(_syncBounds);
    _routeAnimation = null;
    _channel.setMethodCallHandler(null);
    _progressTimer?.cancel();
    _persistProgress();
    unawaited(
      _fullscreen.restore().whenComplete(
        () => WindowChrome.setReaderMode(false),
      ),
    );
    unawaited(_hideNative());
    final server = _server;
    _server = null;
    unawaited(server?.close(force: true));
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    // Native fullscreen resizes the top-level window. WebView2 is a native
    // child window, so its bounds must be recalculated after the resize.
    _syncBounds(force: true);
  }

  Future<void> _syncBoundsSoon() async {
    await Future<void>.delayed(const Duration(milliseconds: 120));
    if (mounted) _syncBounds(force: true);
  }

  void _scheduleProgressSave() {
    _progressDirty = true;
    _progressTimer?.cancel();
    _progressTimer = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _persistProgress();
    });
  }

  void _persistProgress() {
    if (!_progressDirty) return;
    _progressDirty = false;
    final chapters = widget.novel.chapters;
    if (chapters.isEmpty || _lastIndex < 0) return;
    final volume = _volumes[_volumeIndex];
    final chapter = (volume.chapterOffset + _lastIndex).clamp(
      0,
      chapters.length - 1,
    );
    final pct = _lastPct.clamp(0.0, 1.0);
    unawaited(
      widget.state.savePosition(
        novel: widget.novel,
        chapter: chapter,
        offset: pct,
        maximum: 1,
        width: 1,
        paragraphIndex: _lastPage,
        paragraphFraction: 0,
        contentRevision: 'epub-native-v1',
      ),
    );
  }

  Future<void> _hideNative() async {
    _nativeHidden = true;
    try {
      await _channel.invokeMethod<void>('hide');
    } catch (_) {
      // The window may already be closing.
    }
  }

  /// Reader layout preference for EPUB: 'paged' or 'webtoon'. Empty means the
  /// reader page auto-detects image-only comic books and defaults them to
  /// webtoon while keeping text books paginated.
  Future<void> _loadReaderMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final mode = prefs.getString(_readerModeKey);
      if (mode == 'paged' || mode == 'webtoon') _readerModePref = mode;
      final speed = prefs.getDouble(_autoSpeedKey);
      if (speed != null && speed > 0) _autoSpeedPref = speed;
    } catch (_) {
      // A missing preference store falls back to auto detection.
    }
  }

  Future<void> _saveReaderMode(String mode) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_readerModeKey, mode);
    } catch (_) {
      // Persisting the layout preference is best-effort.
    }
  }

  Future<void> _saveAutoSpeed(double speed) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_autoSpeedKey, speed);
    } catch (_) {
      // Persisting the auto-scroll speed is best-effort.
    }
  }

  Future<void> _open() async {
    if (_opening) return;
    _opening = true;
    try {
      await _loadReaderMode();
      final assets = _assets ??= await _loadAssets();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server = server;
      server.listen((request) => unawaited(_serve(request, assets)));
      if (!mounted) {
        await server.close(force: true);
        return;
      }
      await _channel.invokeMethod<void>('ensure');
      _syncBounds(force: true);
      File? fontFile;
      try {
        fontFile = await widget.state.fonts.fontFileFor(
          widget.state.readerFontIdFor(widget.novel.id),
        );
      } catch (_) {
        // A broken custom font must never block opening the book.
        fontFile = null;
      }
      if (mounted) _fontFile = fontFile;
      await _navigate(startIndex: widget.initialChapter);
    } catch (error) {
      if (mounted) {
        setState(() => _hostError = '无法打开阅读器：$error');
      }
    }
  }

  Future<void> _refreshFont() async {
    try {
      _fontFile = await widget.state.fonts.fontFileFor(
        widget.state.readerFontIdFor(widget.novel.id),
      );
    } catch (_) {
      // A broken custom font must never block opening the book.
      _fontFile = null;
    }
  }

  /// Loads reader.html with the current reader settings and the given spine
  /// index inside the selected volume. Used for the initial open, switching
  /// volumes, re-opening after the settings page and reloading fixed-layout
  /// books after a spread change.
  Future<void> _navigate({
    required int startIndex,
    double? fraction,
    int? volume,
  }) async {
    final server = _server;
    if (server == null || !mounted) return;
    _nativeHidden = false;
    final target = (volume ?? _volumeIndex).clamp(0, _volumes.length - 1);
    if (target != _volumeIndex) {
      _volumeIndex = target;
      _lastIndex = -1;
      _lastPage = null;
      _lastPct = 0;
    }
    final volumeInfo = _volumes[_volumeIndex];
    final fontFile = _fontFile;
    var restore = fraction;
    if (restore == null && widget.resumePosition) {
      final saved = widget.state.positionFor(widget.novel.id);
      if (saved != null &&
          saved.chapter == volumeInfo.chapterOffset + startIndex) {
        restore = saved.fraction;
      }
    }
    final query = <String, String>{
      'book': '/book/$_volumeIndex.epub',
      'start': '$startIndex',
      if (restore != null && restore > 0 && restore <= 1)
        'fraction': restore.toStringAsFixed(6),
      if (_volumes.length > 1) ...{
        'volume': '$_volumeIndex',
        'volumes': jsonEncode([for (final v in _volumes) v.title]),
      },
      'spread': widget.state.readerSpread.name,
      'mode': _readerModePref ?? 'auto',
      if (_autoSpeedPref != null)
        'autoSpeed': _autoSpeedPref!.round().toString(),
      'fontSize': widget.state
          .readerFontSizeFor(widget.novel.id)
          .toStringAsFixed(1),
      'lineHeight': widget.state
          .readerLineHeightFor(widget.novel.id)
          .toStringAsFixed(2),
      'fontLabel': widget.state.fontLabel(
        widget.state.readerTypefaceFor(widget.novel.id),
      ),
      if (fontFile != null)
        'fontUrl': 'http://127.0.0.1:${server.port}/reader-font',
    };
    final url =
        'http://127.0.0.1:${server.port}/reader.html?'
        '${Uri(queryParameters: query).query}';
    await _channel.invokeMethod<void>('navigate', {'url': url});
  }

  /// Picks the reader typeface from a compact Flutter dialog. WebView2 is a
  /// native child window above Flutter, so it is hidden while the dialog is
  /// up; afterwards the page reloads with the new font at the same position.
  Future<void> _pickFont() async {
    if (!mounted) return;
    await _hideNative();
    if (!mounted) return;
    final changed = await showReaderFontPopup(
      context,
      widget.state,
      bookId: widget.novel.id,
    );
    if (!mounted) return;
    if (!changed) {
      _nativeHidden = false;
      _syncBounds(force: true);
      return;
    }
    await _refreshFont();
    if (!mounted) return;
    _nativeHidden = false;
    _syncBounds(force: true);
    await _navigate(
      startIndex: _lastIndex >= 0 ? _lastIndex : widget.initialChapter,
      fraction: _lastIndex >= 0 ? _lastPct : null,
    );
  }

  /// foliate-js ES modules served by the loopback HTTP server. The paths are
  /// the URL paths the browser requests (relative imports in view.js), mapped
  /// to the bundled asset files. Keep this list in sync with the foliate/
  /// directory in assets/epub_reader/.
  static const _foliateModules = [
    'view.js',
    'epub.js',
    'epubcfi.js',
    'progress.js',
    'overlayer.js',
    'text-walker.js',
    'paginator.js',
    'fixed-layout.js',
    'mobi.js',
    'fb2.js',
    'comic-book.js',
    'search.js',
    'tts.js',
    'footnotes.js',
    'uri-template.js',
    'quote-image.js',
    'dict.js',
    'vendor/zip.js',
    'vendor/fflate.js',
  ];

  Future<Map<String, Uint8List>> _loadAssets() async {
    Future<Uint8List> load(String name) async {
      final data = await rootBundle.load('assets/epub_reader/$name');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    }

    final assets = <String, Uint8List>{'/reader.html': await load('reader.html')};
    // foliate-js is used as native ES modules (no build step). Load them all
    // up front so the browser's relative imports resolve against the loopback
    // server without touching the filesystem at request time.
    await Future.wait(_foliateModules.map((name) async {
      assets['/foliate/$name'] = await load('foliate/$name');
    }));
    return assets;
  }

  Future<void> _serve(HttpRequest request, Map<String, Uint8List> assets) async {
    final response = request.response;
    try {
      final path = request.uri.path;
      if (path == '/reader-font') {
        final file = _fontFile;
        if (file == null || !await file.exists()) {
          response.statusCode = HttpStatus.notFound;
          await response.close();
          return;
        }
        response.statusCode = HttpStatus.ok;
        response.headers.set(
          'content-type',
          file.path.toLowerCase().endsWith('.otf') ? 'font/otf' : 'font/ttf',
        );
        response.headers.set('cache-control', 'max-age=3600');
        // The book iframe may have an opaque origin; allow the face there.
        response.headers.set('access-control-allow-origin', '*');
        if (request.method != 'HEAD') {
          await response.addStream(file.openRead());
        }
        await response.close();
        return;
      }
      if (path == '/book.epub' ||
          (path.startsWith('/book/') && path.endsWith('.epub'))) {
        final index = path == '/book.epub'
            ? 0
            : int.tryParse(path.substring(6, path.length - 5)) ?? -1;
        if (index < 0 || index >= _volumes.length) {
          response.statusCode = HttpStatus.notFound;
          await response.close();
          return;
        }
        final file = File(_volumes[index].path);
        final length = await file.length();
        final range = _parseRange(request.headers.value('range'), length);
        final start = range?.$1 ?? 0;
        final end = range?.$2 ?? (length - 1);
        response.statusCode = range == null ? HttpStatus.ok : HttpStatus.partialContent;
        response.headers.set('content-type', 'application/epub+zip');
        response.headers.set('accept-ranges', 'bytes');
        response.headers.set('cache-control', 'no-store');
        if (range != null) {
          response.headers.set(
            'content-range',
            'bytes $start-$end/$length',
          );
        }
        response.contentLength = end >= start ? end - start + 1 : 0;
        if (request.method == 'HEAD' || end < start) {
          await response.close();
          return;
        }
        await file.openRead(start, end + 1).pipe(response);
        return;
      }
      final bytes = assets[path];
      if (bytes == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      response.statusCode = HttpStatus.ok;
      response.headers.set(
        'content-type',
        path.endsWith('.html')
            ? 'text/html; charset=utf-8'
            : 'application/javascript; charset=utf-8',
      );
      response.headers.set('cache-control', 'no-store');
      if (request.method != 'HEAD') response.add(bytes);
      await response.close();
    } catch (_) {
      try {
        await response.close();
      } catch (_) {
        // The client may have already dropped the connection.
      }
    }
  }

  (int, int)? _parseRange(String? header, int length) {
    if (header == null || !header.startsWith('bytes=')) return null;
    final spec = header.substring(6).split(',').first.trim();
    final parts = spec.split('-');
    if (parts.length != 2) return null;
    final start = int.tryParse(parts[0]);
    final endText = parts[1];
    if (start == null) return null;
    if (endText.isEmpty) {
      return (start.clamp(0, length - 1), length - 1);
    }
    final end = int.tryParse(endText);
    if (end == null) return null;
    return (start.clamp(0, length - 1), end.clamp(0, length - 1));
  }

  Future<dynamic> _onNativeMessage(MethodCall call) async {
    if (call.method != 'message') return null;
    final raw = call.arguments;
    if (raw is! String) return null;
    Map<String, dynamic> data;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      data = decoded;
    } catch (_) {
      return null;
    }
    final type = data['type'];
    if (type == 'fullscreen') {
      // The controls live inside WebView2 (Flutter widgets are covered by the
      // native child window), so the request arrives from reader.html.
      final enable = data['enable'] == true;
      unawaited(_fullscreen.set(enable));
      unawaited(_syncBoundsSoon());
    } else if (type == 'pick-font' || type == 'open-settings') {
      unawaited(_pickFont());
    } else if (type == 'drag') {
      unawaited(WindowChrome.drag());
    } else if (type == 'maximize') {
      unawaited(WindowChrome.toggleMaximize());
    } else if (type == 'reload') {
      final index = data['index'];
      final fraction = data['fraction'];
      final volume = data['volume'];
      final nextVolume = volume is int
          ? volume.clamp(0, _volumes.length - 1)
          : _volumeIndex;
      final switching = nextVolume != _volumeIndex;
      final start = index is int && index >= 0
          ? index
          : switching
          ? 0
          : (_lastIndex >= 0 ? _lastIndex : widget.initialChapter);
      unawaited(
        _navigate(
          startIndex: start,
          fraction: fraction is num ? fraction.toDouble() : null,
          volume: nextVolume,
        ),
      );
    } else if (type == 'setting') {
      final key = data['key'];
      final value = data['value'];
      if (key == 'fontSize' && value is num) {
        unawaited(widget.state.setFontSize(value.toDouble()));
      } else if (key == 'lineHeight' && value is num) {
        unawaited(widget.state.setLineHeight(value.toDouble()));
      } else if (key == 'spread' && value is String) {
        for (final spread in ReaderSpread.values) {
          if (spread.name == value) {
            unawaited(widget.state.setReaderSpread(spread));
            break;
          }
        }
      } else if (key == 'mode' && value is String) {
        final mode = value == 'webtoon' ? 'webtoon' : 'paged';
        if (_readerModePref != mode) {
          _readerModePref = mode;
          unawaited(_saveReaderMode(mode));
        }
      } else if (key == 'autoScrollSpeed' && value is num) {
        final speed = value.toDouble();
        if (_autoSpeedPref != speed) {
          _autoSpeedPref = speed;
          unawaited(_saveAutoSpeed(speed));
        }
      }
    } else if (type == 'exit') {
      if (mounted) Navigator.maybePop(context);
    } else if (type == 'host-error' || type == 'host-fatal') {
      if (mounted) {
        setState(() => _hostError = '${data['message'] ?? 'WebView2 不可用'}');
      }
    } else if (type == 'nav-failed') {
      unawaited(_hideNative());
      if (mounted) {
        setState(
          () => _hostError = '页面加载失败（WebView2 错误码 ${data['status']}）。'
              '若反复出现，请检查 Edge WebView2 运行时或显卡驱动。',
        );
      }
    } else if (type == 'relocated') {
      final index = data['index'];
      final total = data['spineLength'];
      final pct = data['percentage'];
      final page = data['page'];
      final pageTotal = data['pageTotal'];
      final buffer = StringBuffer();
      if (index is int && total is int && total > 0) {
        buffer.write('${index + 1} / $total');
      }
      if (page is int && pageTotal is int && pageTotal > 1) {
        if (buffer.isNotEmpty) buffer.write('  ·  ');
        buffer.write('$page / $pageTotal');
      }
      if (pct is num) {
        if (buffer.isNotEmpty) buffer.write('  ·  ');
        buffer.write('${(pct.clamp(0, 1) * 100).round()}%');
      }
      if (index is int) _lastIndex = index;
      if (page is int) _lastPage = page;
      if (pct is num) _lastPct = pct.clamp(0.0, 1.0).toDouble();
      if (_lastIndex >= 0) _scheduleProgressSave();
      final label = buffer.toString();
      if (mounted && (label != _progressLabel || _hostError != null)) {
        setState(() {
          _progressLabel = label;
          _hostError = null;
        });
      }
    } else if (type == 'js-error' || type == 'error') {
      debugPrint('EPUB reader: $raw');
    }
    return null;
  }

  void _syncBounds({bool force = false}) {
    if (!mounted) return;
    final context = _regionKey.currentContext;
    if (context == null) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final origin = box.localToGlobal(Offset.zero);
    final ratio = View.of(context).devicePixelRatio;
    final bounds = <int>[
      (origin.dx * ratio).round(),
      (origin.dy * ratio).round(),
      (box.size.width * ratio).round(),
      (box.size.height * ratio).round(),
    ];
    if (!force && _lastBounds != null) {
      final last = _lastBounds!;
      if (last[0] == bounds[0] &&
          last[1] == bounds[1] &&
          last[2] == bounds[2] &&
          last[3] == bounds[3]) {
        return;
      }
    }
    _lastBounds = bounds;
    unawaited(
      _channel.invokeMethod<void>('setBounds', {
        'x': bounds[0],
        'y': bounds[1],
        'width': bounds[2],
        'height': bounds[3],
        'visible': !_nativeHidden,
      }).catchError((Object _) {}),
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    // While WebView2 is up, reader.html owns Escape (exit fullscreen first,
    // otherwise back). Handling it here too would pop the route twice.
    if (_hostError == null &&
        (event is KeyDownEvent || event is KeyRepeatEvent) &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    return _fullscreen.onKey(
      event,
      onBack: () => Navigator.maybePop(context),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _background,
      body: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  WidgetsBinding.instance.addPostFrameCallback(
                    (_) => _syncBounds(),
                  );
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      const ColoredBox(color: _pageBackground),
                      SizedBox.expand(key: _regionKey),
                      if (_hostError != null)
                        const ColoredBox(color: _pageBackground),
                      if (_hostError != null)
                        Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              _hostError!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Color(0xFF5E5A52),
                                fontSize: 14,
                                height: 1.6,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
