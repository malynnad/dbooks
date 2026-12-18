import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'catalog.dart';
import 'library_state.dart';

/// Native EPUB reader for Windows.
///
/// Serves the stored EPUB original and a bundled epub.js page from a loopback
/// HTTP server, then renders it in an embedded WebView2 (Microsoft Edge)
/// control. The book's own XHTML/CSS is laid out by the browser engine, so
/// import is a plain file copy and the reader does not parse chapter markup.
class EpubReaderPage extends StatefulWidget {
  const EpubReaderPage({
    super.key,
    required this.novel,
    required this.state,
    required this.path,
  });

  final Novel novel;
  final LibraryState state;
  final String path;

  @override
  State<EpubReaderPage> createState() => _EpubReaderPageState();
}

class _EpubReaderPageState extends State<EpubReaderPage> {
  static const _channel = MethodChannel('dbooks/webview');
  static const _background = Color(0xFF171717);

  final _regionKey = GlobalKey();
  HttpServer? _server;
  Map<String, Uint8List>? _assets;
  String? _hostError;
  String _progressLabel = '';
  List<int>? _lastBounds;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler(_onNativeMessage);
    unawaited(widget.state.rememberNovel(widget.novel));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncBounds();
      unawaited(_open());
    });
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    unawaited(_hideNative());
    final server = _server;
    _server = null;
    unawaited(server?.close(force: true));
    super.dispose();
  }

  Future<void> _hideNative() async {
    try {
      await _channel.invokeMethod<void>('hide');
    } catch (_) {
      // The window may already be closing.
    }
  }

  Future<void> _open() async {
    if (_opening) return;
    _opening = true;
    try {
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
      final url =
          'http://127.0.0.1:${server.port}/reader.html?book=/book.epub';
      await _channel.invokeMethod<void>('navigate', {'url': url});
    } catch (error) {
      if (mounted) {
        setState(() => _hostError = '无法打开 EPUB 阅读器：$error');
      }
    }
  }

  Future<Map<String, Uint8List>> _loadAssets() async {
    Future<Uint8List> load(String name) async {
      final data = await rootBundle.load('assets/epub_reader/$name');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    }

    final results = await Future.wait([
      load('reader.html'),
      load('epub.min.js'),
      load('jszip.min.js'),
    ]);
    return {
      '/reader.html': results[0],
      '/epub.min.js': results[1],
      '/jszip.min.js': results[2],
    };
  }

  Future<void> _serve(HttpRequest request, Map<String, Uint8List> assets) async {
    final response = request.response;
    try {
      final path = request.uri.path;
      if (path == '/book.epub') {
        final file = File(widget.path);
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
    if (type == 'exit') {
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
      final label = buffer.toString();
      if (mounted &&
          (label != _progressLabel || _hostError != null)) {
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
        'visible': true,
      }).catchError((Object _) {}),
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.maybePop(context);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    return Scaffold(
      backgroundColor: _background,
      body: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(12, topInset + 8, 16, 8),
              child: Row(
                children: [
                  _BarButton(
                    icon: Icons.chevron_left_rounded,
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
                  if (_progressLabel.isNotEmpty)
                    Text(
                      _progressLabel,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: .62),
                        fontSize: 13,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  WidgetsBinding.instance.addPostFrameCallback(
                    (_) => _syncBounds(),
                  );
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      const ColoredBox(color: _background),
                      SizedBox.expand(key: _regionKey),
                      if (_hostError != null)
                        Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              _hostError!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white70,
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

class _BarButton extends StatelessWidget {
  const _BarButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: Colors.white.withValues(alpha: .1),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Icon(icon, size: 20, color: Colors.white),
          ),
        ),
      ),
    );
  }
}
