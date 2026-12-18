/// Windows-only PDF import backend.
///
/// There is no native PDF engine on the Windows build. Instead of converting
/// PDFs the Android way (PDFBox -> EPUB), this module uses the pdfrx/PDFium
/// engine to render every page into a JPEG and packs those images into a
/// minimal EPUB. The existing local-book EPUB importer then handles it as an
/// ordinary image book, so the reader, shelf, progress and navigation all work
/// unchanged. Layout is fully preserved because each page is a rendered image.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';

/// Rendering density. 150 dpi is a good balance of legibility and file size
/// for Chinese text pages; PDFium renders at the requested pixel size.
const _pdfRenderDpi = 150.0;

/// Guard against pathological documents producing unbounded output.
const _maxPages = 10000;

Future<void>? _initialized;
Future<void> _ensureInitialized() =>
    _initialized ??= pdfrxFlutterInitialize().catchError((Object error) {
      _initialized = null;
      throw error;
    });

/// Render [source] PDF into a temporary EPUB whose pages are full-page images.
///
/// Returns the path of the generated EPUB. Callers own the file and should
/// remove it via [disposePdfImport] once the book has been imported.
/// [onProgress] reports (pageIndex, pageCount) starting at 1.
Future<String> renderPdfToEpub(
  String source, {
  required String title,
  void Function(int done, int total)? onProgress,
}) async {
  await _ensureInitialized();

  final document = await PdfDocument.openFile(source);
  final pages = document.pages;
  if (pages.isEmpty) {
    await document.dispose();
    throw const FormatException('PDF 没有可阅读的页面');
  }
  if (pages.length > _maxPages) {
    await document.dispose();
    throw const FormatException('PDF 页数超过 $_maxPages 页，无法导入');
  }

  final safeTitle = title.trim().isEmpty ? 'PDF' : title.trim();
  final identifier = sha256
      .convert('$source:${await File(source).length()}'.codeUnits)
      .toString()
      .substring(0, 16);

  final archive = Archive();
  // EPUB requires the mimetype entry first and stored (uncompressed).
  final mimetypeBytes = utf8.encode('application/epub+zip');
  archive.addFile(ArchiveFile.noCompress('mimetype', mimetypeBytes.length, mimetypeBytes));
  archive.addFile(
    ArchiveFile.string(
      'META-INF/container.xml',
      '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''',
    ),
  );

  final manifest = StringBuffer();
  final spine = StringBuffer();
  manifest.writeln(
    '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
  );

  final count = pages.length;
  for (var i = 0; i < count; i++) {
    final page = pages[i];
    final width = (page.width * _pdfRenderDpi / 72).round().clamp(1, 6000);
    final height = (page.height * _pdfRenderDpi / 72).round().clamp(1, 6000);
    final rendered = await page.render(width: width, height: height);
    if (rendered == null) {
      await document.dispose();
      throw FormatException('PDF 第 ${i + 1} 页无法渲染');
    }
    Uint8List jpegBytes;
    try {
      final image = rendered.createImageNF();
      jpegBytes = Uint8List.fromList(img.encodeJpg(image, quality: 82));
    } finally {
      rendered.dispose();
    }
    final imageName = 'page-${i + 1}.jpg';
    final chapterName = 'page-${i + 1}.xhtml';
    // Images must live beside the XHTML/OPF under OEBPS: the importer resolves
    // <img src> relative to the chapter path, so a root-level image is lost.
    archive.addFile(
      ArchiveFile('OEBPS/$imageName', jpegBytes.length, jpegBytes),
    );
    archive.addFile(
      ArchiveFile.string(
        'OEBPS/$chapterName',
        '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>第 ${i + 1} 页</title></head>
<body>
  <img src="$imageName" alt="第 ${i + 1} 页"/>
</body>
</html>''',
      ),
    );
    manifest.writeln(
      '<item id="img${i + 1}" href="$imageName" media-type="image/jpeg"/>',
    );
    manifest.writeln(
      '<item id="page${i + 1}" href="$chapterName" media-type="application/xhtml+xml"/>',
    );
    spine.writeln('<itemref idref="page${i + 1}"/>');
    onProgress?.call(i + 1, count);
  }
  await document.dispose();

  final navItems = StringBuffer();
  for (var i = 0; i < count; i++) {
    navItems.writeln(
      '<li><a href="page-${i + 1}.xhtml">第 ${i + 1} 页</a></li>',
    );
  }
  archive.addFile(
    ArchiveFile.string(
      'OEBPS/nav.xhtml',
      '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>目录</title></head>
<body>
  <nav epub:type="toc"><h1>目录</h1><ol>$navItems</ol></nav>
</body>
</html>''',
    ),
  );
  archive.addFile(
    ArchiveFile.string(
      'OEBPS/content.opf',
      '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="bookid">urn:uuid:$identifier</dc:identifier>
    <dc:title>${_escapeXml(safeTitle)}</dc:title>
    <dc:language>zh-CN</dc:language>
    <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
  </metadata>
  <manifest>
    $manifest
  </manifest>
  <spine>
    $spine
  </spine>
</package>''',
    ),
  );

  final encoded = ZipEncoder().encode(archive);
  if (encoded == null) throw const FormatException('PDF 转换后的书籍打包失败');

  final cache = await Directory.systemTemp.createTemp('wenku-pdf-');
  final output = File('${cache.path}/$identifier.epub');
  await output.writeAsBytes(encoded, flush: true);
  return output.path;
}

/// Remove the temporary directory holding a generated EPUB.
Future<void> disposePdfImport(String epubPath) async {
  try {
    final directory = Directory(epubPath).parent;
    if (directory.path.contains('wenku-pdf-') && await directory.exists()) {
      await directory.delete(recursive: true);
    }
  } catch (_) {
    // Cleanup is best effort; the importer already copied what it needs.
  }
}

String _escapeXml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
