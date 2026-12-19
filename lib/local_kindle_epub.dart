import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:kindle_unpack/kindle_unpack.dart' hide CompressionType;

/// Pixel dimensions read from an image's header. Only the first few bytes are
/// inspected, so probing hundreds of photos in a picture book stays cheap.
({int width, int height})? _imageDimensions(
  Uint8List data,
  ImageFormat format,
) {
  int be16(int i) => (data[i] << 8) | data[i + 1];
  int be32(int i) => (data[i] << 24) | (data[i + 1] << 16) | (be16(i + 2));
  int le32(int i) =>
      data[i] | (data[i + 1] << 8) | (data[i + 2] << 16) | (data[i + 3] << 24);

  switch (format) {
    case ImageFormat.png:
      if (data.length >= 24) return (width: be32(16), height: be32(20));
    case ImageFormat.gif:
      if (data.length >= 10) {
        return (
          width: data[6] | (data[7] << 8),
          height: data[8] | (data[9] << 8),
        );
      }
    case ImageFormat.bmp:
      if (data.length >= 26) return (width: le32(18), height: le32(22).abs());
    case ImageFormat.jpeg:
      // Walk JPEG segments until a Start-of-Frame marker is found.
      var i = 2;
      while (i + 9 < data.length) {
        if (data[i] != 0xFF) {
          i++;
          continue;
        }
        final marker = data[i + 1];
        if (marker >= 0xC0 &&
            marker <= 0xCF &&
            marker != 0xC4 &&
            marker != 0xC8 &&
            marker != 0xCC) {
          final height = be16(i + 5);
          final width = be16(i + 7);
          if (width > 0 && height > 0) {
            return (width: width, height: height);
          }
        }
        if (marker == 0xD8 ||
            marker == 0xD9 ||
            (marker >= 0xD0 && marker <= 0xD7)) {
          i += 2;
          continue;
        }
        final length = be16(i + 2);
        if (length < 2) break;
        i += 2 + length;
      }
    case ImageFormat.svg:
      // SVG intrinsic size is rarely declared in a way worth parsing here.
      break;
  }
  return null;
}

/// Result of converting a Kindle book into an EPUB that can be rendered by
/// epub.js in the Windows WebView2 reader.
class KindleEpubResult {
  const KindleEpubResult({
    required this.chapters,
    required this.title,
    required this.author,
    this.coverName,
  });

  /// Directory titles, one per spine item, in spine order.
  final List<String> chapters;
  final String title;
  final String author;
  final String? coverName;
}

/// Convert a MOBI / AZW / AZW3 / PRC file into an EPUB 3 archive.
///
/// `kindle_unpack` provides the decompressed markup and images; this function
/// repairs the Kindle-specific markup (MOBI7 `recindex` image references,
/// `<mbp:pagebreak>`, `filepos` links, malformed tags), splits page breaks into
/// individual XHTML documents and packages everything as a well-formed EPUB.
Future<KindleEpubResult> writeKindleAsEpub(
  Uint8List source, {
  required String outputPath,
  required String assetDirectory,
}) async {
  final book = KindleBook.fromBytes(source);
  final imagesByBlock = <int, ExtractedImage>{
    for (final image in book.images.all) image.blockIndex: image,
  };
  final imagesByName = <String, ExtractedImage>{
    for (final image in book.images.all) image.name: image,
  };
  final flowsByIndex = <int, FlowSection>{
    for (final flow in book.flows?.flows ?? const <FlowSection>[])
      flow.index: flow,
  };
  final inlineCss = <String>[];
  final context = _ConvertContext(
    imagesByBlock: imagesByBlock,
    imagesByName: imagesByName,
    flowsByIndex: flowsByIndex,
    inlineCss: inlineCss,
  );

  final pages = <_Page>[];
  final titles = <String>[];

  void addPage(_Page page, {required String? tocLabel}) {
    page.number = pages.length;
    page.title = _pageTitle(page, index: page.number, fallback: tocLabel);
    pages.add(page);
    titles.add(page.title!);
  }

  if (book.format == KindleFormat.mobi7Only) {
    // Split the raw MOBI7 markup at <mbp:pagebreak> byte boundaries so the
    // recorded page titles (from filepos links) can be mapped back exactly.
    final rawBytes = book.rawML;
    final latin = latin1.decode(rawBytes);
    final starts = <int>[0];
    for (final match in _pageBreakPattern.allMatches(latin)) {
      if (match.end < rawBytes.length) starts.add(match.end);
    }
    final pageTitles = _mobi7TocTitles(latin, starts);
    for (var i = 0; i < starts.length; i++) {
      final end = i + 1 < starts.length ? starts[i + 1] : rawBytes.length;
      if (end <= starts[i]) continue;
      final chunk = utf8.decode(
        rawBytes.sublist(starts[i], end),
        allowMalformed: true,
      );
      final page = _convertPage(chunk, context);
      if (page == null) continue;
      addPage(page, tocLabel: pageTitles[i]);
    }
  } else {
    // KF8 books are already split into per-file XHTML parts by kindle_unpack.
    for (final part in book.parts) {
      final chunk = utf8.decode(part.bytes, allowMalformed: true);
      final page = _convertPage(chunk, context);
      if (page == null) continue;
      addPage(page, tocLabel: null);
    }
  }

  if (pages.isEmpty) {
    throw const FormatException('无法解析这本 Kindle 书籍，可能已加密或文件损坏');
  }

  // A picture book (photo collection, comic) consists almost entirely of
  // image-only pages. Such books need a fixed-layout EPUB so the renderer
  // fits each full-page image instead of reflowing it into text columns.
  final imagePageCount = pages.where((p) => p.imageOnly).length;
  final sizedPages = pages.where((p) => p.imageWidth != null).toList();
  // Without at least one measurable image size there is no viewport to
  // declare, so stay with the reflowable renderer rather than emit an
  // invalid fixed-layout EPUB.
  final isPictureBook =
      imagePageCount >= 3 &&
      imagePageCount / pages.length >= 0.8 &&
      sizedPages.isNotEmpty;
  // Use the most common image size as the book-wide viewport fallback.
  final viewportCounts = <String, int>{};
  for (final page in sizedPages) {
    final key = 'width=${page.imageWidth},height=${page.imageHeight}';
    viewportCounts[key] = (viewportCounts[key] ?? 0) + 1;
  }
  String? commonViewport;
  if (viewportCounts.isNotEmpty) {
    commonViewport = viewportCounts.entries.reduce(
      (a, b) => b.value > a.value ? b : a,
    ).key;
  }

  final title = book.title.trim().isEmpty ? '未命名书籍' : book.title.trim();
  final author = (book.exth?.authors ?? const <String>[]).join('、').trim();
  final rawLanguage = (book.exth?.language ?? '').trim();
  final language = RegExp(r'^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$').hasMatch(rawLanguage)
      ? rawLanguage
      : 'zh-CN';

  // Cover image is written next to the EPUB so the shelf can show it.
  String? coverName;
  final cover = book.images.cover;
  if (cover != null) {
    coverName = 'cover.${cover.format.extension}';
    try {
      io.File(
        '$assetDirectory/$coverName',
      ).writeAsBytesSync(cover.data, flush: true);
    } catch (_) {
      coverName = null;
    }
  }

  final cssFlows = <String, String>{};
  final flowList = (book.flows?.flows ?? const <FlowSection>[]);
  for (final flow in flowList) {
    if (flow.kind != FlowKind.css) continue;
    cssFlows['flow${flow.index.toString().padLeft(4, '0')}.css'] = utf8.decode(
      flow.bytes,
      allowMalformed: true,
    );
  }
  final inlineCssText = inlineCss
      .where((value) => value.trim().isNotEmpty)
      .join('\n');
  final styleNames = <String>[
    'style.css',
    for (final name in cssFlows.keys) name,
  ];

  final encoder = ZipFileEncoder()..create(outputPath);
  void add(String name, List<int> data, {bool store = false}) {
    final file = ArchiveFile.bytes(name, data);
    if (store) file.compression = CompressionType.none;
    encoder.addArchiveFile(file);
  }

  try {
    add('mimetype', utf8.encode('application/epub+zip'), store: true);
    add('META-INF/container.xml', utf8.encode(_containerXml));

    final manifest = StringBuffer();
    manifest.writeln(
      '    <item id="nav" href="nav.xhtml" '
      'media-type="application/xhtml+xml" properties="nav"/>',
    );
    manifest.writeln(
      '    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
    );
    manifest.writeln(
      '    <item id="css0" href="Styles/style.css" media-type="text/css"/>',
    );
    for (var i = 0; i < cssFlows.length; i++) {
      final name = cssFlows.keys.elementAt(i);
      manifest.writeln(
        '    <item id="css${i + 1}" href="Styles/$name" media-type="text/css"/>',
      );
    }

    for (var i = 0; i < book.fonts.length; i++) {
      final font = book.fonts[i];
      final name = 'font${i.toString().padLeft(4, '0')}.${font.format.extension}';
      add('OEBPS/Fonts/$name', font.payload);
      manifest.writeln(
        '    <item id="font$i" href="Fonts/$name" '
        'media-type="${_fontMime(font.format)}"/>',
      );
    }

    final cssHrefs = [for (final name in styleNames) '../Styles/$name'];
    for (var i = 0; i < pages.length; i++) {
      final page = pages[i];
      manifest.writeln(
        '    <item id="p$i" href="Text/${page.fileName}" '
        'media-type="application/xhtml+xml"/>',
      );
      add(
        'OEBPS/Text/${page.fileName}',
        utf8.encode(
          _documentXhtml(
            page,
            language: language,
            cssHrefs: cssHrefs,
            fixedLayout: isPictureBook,
            commonViewport: commonViewport,
          ),
        ),
      );
    }

    final writtenImages = <String>{};
    for (final image in book.images.all) {
      if (!writtenImages.add(image.name)) continue;
      add('OEBPS/Images/${image.name}', image.data);
    }
    for (var i = 0; i < book.images.all.length; i++) {
      final image = book.images.all[i];
      manifest.writeln(
        '    <item id="img${image.blockIndex}" href="Images/${image.name}" '
        'media-type="${_imageMime(image.format)}"/>',
      );
    }

    add('OEBPS/Styles/style.css', utf8.encode(_baseCss));
    for (final entry in cssFlows.entries) {
      add('OEBPS/Styles/${entry.key}', utf8.encode(entry.value));
    }
    if (inlineCssText.isNotEmpty) {
      add('OEBPS/Styles/inline.css', utf8.encode(inlineCssText));
    }

    add('OEBPS/nav.xhtml', utf8.encode(_navXhtml(pages, language)));
    add('OEBPS/toc.ncx', utf8.encode(_ncx(pages, title)));

    final spine = StringBuffer();
    for (var i = 0; i < pages.length; i++) {
      spine.writeln('    <itemref idref="p$i"/>');
    }
    final modified = DateTime.now().toUtc().toIso8601String().substring(0, 19);
    final identifier = _escapeXml(
      book.exth?.asin ?? 'urn:kindle:${book.mobi.uniqueId}',
    );
    final opf = StringBuffer()
      ..write('<?xml version="1.0" encoding="utf-8"?>\n')
      ..write(
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
        'unique-identifier="bookid" xml:lang="$language">\n',
      )
      ..write('  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\n')
      ..write('    <dc:identifier id="bookid">$identifier</dc:identifier>\n')
      ..write('    <dc:title>${_escapeXml(title)}</dc:title>\n')
      ..write('    <dc:language>$language</dc:language>\n')
      ..write(
        author.isEmpty ? '' : '    <dc:creator>${_escapeXml(author)}</dc:creator>\n',
      )
      ..write('    <meta property="dcterms:modified">${modified}Z</meta>\n')
      ..write(
        isPictureBook
            ? '    <meta property="rendition:layout">pre-paginated</meta>\n'
                '    <meta property="rendition:spread">none</meta>\n'
                '    <meta property="rendition:viewport">$commonViewport</meta>\n'
            : '',
      )
      ..write('  </metadata>\n')
      ..write('  <manifest>\n$manifest  </manifest>\n')
      ..write('  <spine toc="ncx">\n$spine  </spine>\n')
      ..write('</package>\n');
    add('OEBPS/content.opf', utf8.encode(opf.toString()));
  } finally {
    await encoder.close();
  }

  return KindleEpubResult(
    chapters: titles,
    title: title,
    author: author,
    coverName: coverName,
  );
}

final _pageBreakPattern = RegExp(
  r'<mbp:pagebreak\b[^>]*>',
  caseSensitive: false,
);

String _pageTitle(_Page page, {required int index, String? fallback}) {
  final heading = page.heading?.trim() ?? '';
  if (heading.isNotEmpty && heading.length <= 80) return heading;
  final count = index + 1;
  final label = fallback?.trim() ?? '';
  if (label.isNotEmpty &&
      !RegExp(
        r'^(page[\s_-]*\d+|第?\s*\d+\s*页?)$',
        caseSensitive: false,
      ).hasMatch(label)) {
    return label.length > 80 ? label.substring(0, 80) : label;
  }
  if (!page.hasText && page.imageCount > 0) {
    return '第 ${count.toString().padLeft(3, '0')} 页';
  }
  final text = page.text.trim();
  if (text.isNotEmpty) {
    final firstLine = text.split('\n').first.trim();
    if (firstLine.isNotEmpty && firstLine.length <= 60) return firstLine;
    if (firstLine.isNotEmpty) {
      return '${firstLine.substring(0, 24)}…';
    }
  }
  return '第 $count 章';
}

/// MOBI7 tables of contents are regular anchors carrying a `filepos` byte
/// offset into the raw markup. Map each label to the page that contains it.
List<String?> _mobi7TocTitles(String latinHtml, List<int> pageStarts) {
  final titles = List<String?>.filled(pageStarts.length, null);
  final anchorPattern = RegExp(
    r'''<a\b[^>]*\bfilepos\s*=\s*"?(\d+)"?[^>]*>([\s\S]*?)</a>''',
    caseSensitive: false,
  );
  for (final match in anchorPattern.allMatches(latinHtml)) {
    final filepos = int.tryParse(match.group(1)!);
    if (filepos == null || filepos < 0) continue;
    final rawLabel = match.group(2) ?? '';
    String label;
    try {
      final bytes = latin1.encode(rawLabel);
      label =
          (html_parser
                  .parseFragment(
                    utf8.decode(bytes, allowMalformed: true),
                  )
                  .text ??
              '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
    } catch (_) {
      continue;
    }
    if (label.isEmpty || label.length > 80) continue;
    final pageIndex = _pageIndexAt(pageStarts, filepos);
    if (pageIndex < 0 || pageIndex >= titles.length) continue;
    titles[pageIndex] ??= label;
  }
  return titles;
}

int _pageIndexAt(List<int> starts, int offset) {
  if (offset < starts[0]) return 0;
  var low = 0, high = starts.length - 1;
  while (low < high) {
    final mid = (low + high + 1) >> 1;
    if (starts[mid] <= offset) {
      low = mid;
    } else {
      high = mid - 1;
    }
  }
  return low;
}

_Page? _convertPage(String chunk, _ConvertContext context) {
  if (chunk.trim().isEmpty) return null;
  dom.Document document;
  try {
    document = html_parser.parse(chunk);
  } catch (_) {
    return null;
  }
  for (final style in document.querySelectorAll('style')) {
    final text = style.text;
    if (text.trim().isNotEmpty) context.inlineCss.add(text);
  }
  final body = document.body;
  if (body == null) return null;
  final heading = document
      .querySelector('h1, h2, h3, h4, h5, h6')
      ?.text
      .trim();
  final page = _Page()..heading = heading;
  final builder = _PageBuilder(context, page);
  for (final node in body.nodes) {
    builder.write(node);
  }
  page.bodyHtml = builder.buffer.toString();
  page.imageOnly = !page.hasText && page.imageCount > 0;
  page.text = builder.textBuffer.toString().trim();
  if (!page.hasText && page.imageCount == 0) return null;
  if (page.bodyHtml.trim().isEmpty) return null;
  return page;
}

class _Page {
  late int number;
  late String bodyHtml;
  bool imageOnly = false;
  int imageCount = 0;
  bool hasText = false;
  String? heading;
  String text = '';
  String? title;
  int? imageWidth;
  int? imageHeight;
  String get fileName => 'part${number.toString().padLeft(4, '0')}.xhtml';
}

class _ConvertContext {
  _ConvertContext({
    required this.imagesByBlock,
    required this.imagesByName,
    required this.flowsByIndex,
    required this.inlineCss,
  });

  final Map<int, ExtractedImage> imagesByBlock;
  final Map<String, ExtractedImage> imagesByName;
  final Map<int, FlowSection> flowsByIndex;
  final List<String> inlineCss;
}

class _PageBuilder {
  _PageBuilder(this.context, this.page);

  final _ConvertContext context;
  final _Page page;
  final buffer = StringBuffer();
  final textBuffer = StringBuffer();

  void write(dom.Node node) {
    if (node is dom.Text) {
      final value = node.data;
      if (value.trim().isNotEmpty) page.hasText = true;
      textBuffer.write(value);
      buffer.write(_escapeText(value));
      return;
    }
    if (node is! dom.Element) return;
    final tag = (node.localName ?? '').toLowerCase();
    if (tag.isEmpty) return;
    if (tag == 'script' ||
        tag == 'style' ||
        tag == 'guide' ||
        tag == 'head' ||
        tag == 'title' ||
        tag == 'meta' ||
        tag == 'link' ||
        tag == 'base') {
      return;
    }
    if (tag.contains(':')) {
      // Unknown vendor namespaces such as <mbp:pagebreak> or <mbp:...>.
      for (final child in node.nodes) {
        write(child);
      }
      return;
    }
    if (!RegExp(r'^[a-z][a-z0-9-]*$').hasMatch(tag)) {
      for (final child in node.nodes) {
        write(child);
      }
      return;
    }
    if (tag == 'img') {
      _writeImage(node);
      return;
    }
    if (tag == 'image') {
      _writeSvgImage(node);
      return;
    }
    if (tag == 'a') {
      _writeAnchor(node);
      return;
    }
    if (tag == 'br' || tag == 'hr') {
      buffer.write('<$tag/>');
      return;
    }
    if (tag == 'p' || tag == 'div' || tag == 'section' || tag == 'table') {
      final attrs = _serializeAttrs(
        node,
        skip: const {'height', 'width', 'align', 'vspace', 'hspace'},
      );
      buffer.write('<$tag$attrs>');
      for (final child in node.nodes) {
        write(child);
      }
      buffer.write('</$tag>');
      textBuffer.write('\n');
      return;
    }
    final attrs = _serializeAttrs(node);
    buffer.write('<$tag$attrs>');
    for (final child in node.nodes) {
      write(child);
    }
    buffer.write('</$tag>');
    if (tag == 'h1' ||
        tag == 'h2' ||
        tag == 'h3' ||
        tag == 'h4' ||
        tag == 'h5' ||
        tag == 'h6' ||
        tag == 'li') {
      textBuffer.write('\n');
    }
  }

  void _writeImage(dom.Element node) {
    String? src;
    final recindex = node.attributes['recindex'];
    ExtractedImage? usedImage;
    if (recindex != null) {
      final index = int.tryParse(recindex.trim());
      final image = index == null ? null : context.imagesByBlock[index];
      if (image != null) {
        src = '../Images/${image.name}';
        usedImage = image;
      }
    }
    final rawSrc = node.attributes['src'];
    if (src == null && rawSrc != null && rawSrc.trim().isNotEmpty) {
      final value = rawSrc.trim();
      if (value.startsWith('kindle:embed:')) {
        final number = value.substring('kindle:embed:'.length).split('?').first;
        final index = _decodeKindleBase32(number);
        final image = index == null ? null : context.imagesByBlock[index];
        if (image != null) {
          src = '../Images/${image.name}';
          usedImage = image;
        }
      } else if (value.startsWith('kindle:')) {
        src = null;
      } else if (value.startsWith('http://') ||
          value.startsWith('https://') ||
          value.startsWith('data:')) {
        src = value;
      } else {
        final base = value.split('/').last.split('?').first;
        final image = context.imagesByName[base];
        if (image != null) {
          src = '../Images/${image.name}';
          usedImage = image;
        }
      }
    }
    if (src == null) return;
    page.imageCount++;
    if (page.imageWidth == null && usedImage != null) {
      final size = _imageDimensions(usedImage.data, usedImage.format);
      if (size != null) {
        page.imageWidth = size.width;
        page.imageHeight = size.height;
      }
    }
    buffer.write('<img src="${_escapeAttr(src)}" alt=""/>');
  }

  void _writeSvgImage(dom.Element node) {
    final href = node.attributes['xlink:href'] ?? node.attributes['href'];
    if (href == null) return;
    if (href.startsWith('kindle:embed:')) {
      final number = href.substring('kindle:embed:'.length).split('?').first;
      final index = _decodeKindleBase32(number);
      final image = index == null ? null : context.imagesByBlock[index];
      if (image != null) {
        buffer.write(
          '<img src="../Images/${_escapeAttr(image.name)}" alt=""/>',
        );
        page.imageCount++;
        if (page.imageWidth == null) {
          final size = _imageDimensions(image.data, image.format);
          if (size != null) {
            page.imageWidth = size.width;
            page.imageHeight = size.height;
          }
        }
      }
    }
  }

  void _writeAnchor(dom.Element node) {
    String? href = node.attributes['href'];
    final filepos = node.attributes['filepos'];
    if (filepos != null || (href != null && href.startsWith('kindle:'))) {
      href = null;
    }
    if (href != null && href.trim().isEmpty) href = null;
    if (href != null && href.startsWith('#')) href = null;
    if (href == null) {
      buffer.write('<span>');
    } else {
      buffer.write('<a href="${_escapeAttr(href)}">');
    }
    for (final child in node.nodes) {
      write(child);
    }
    buffer.write(href == null ? '</span>' : '</a>');
  }

  String _serializeAttrs(dom.Element node, {Set<String> skip = const {}}) {
    final out = StringBuffer();
    node.attributes.forEach((rawKey, value) {
      final key = rawKey.toString().toLowerCase();
      if (skip.contains(key)) return;
      if (key.startsWith('on')) return;
      if (key.startsWith('data-mce')) return;
      if (!RegExp(r'^[a-z_:][a-z0-9._:-]*$').hasMatch(key)) return;
      if (key.contains(':') && !key.startsWith('xml:')) return;
      out.write(' $key="${_escapeAttr(value)}"');
    });
    return out.toString();
  }
}

int? _decodeKindleBase32(String raw) {
  final text = raw.trim().toLowerCase();
  if (text.isEmpty) return null;
  var value = 0;
  for (final code in text.codeUnits) {
    int digit;
    if (code >= 0x30 && code <= 0x39) {
      digit = code - 0x30;
    } else if (code >= 0x61 && code <= 0x76) {
      digit = 10 + code - 0x61;
    } else {
      return null;
    }
    value = value * 32 + digit;
  }
  return value;
}

String _escapeText(String text) =>
    text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

String _escapeAttr(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll('\n', '&#10;')
    .replaceAll('\r', '&#13;')
    .replaceAll('\t', '&#9;');

String _escapeXml(String value) => _escapeAttr(value).replaceAll("'", '&apos;');

String _documentXhtml(
  _Page page, {
  required String language,
  required List<String> cssHrefs,
  bool fixedLayout = false,
  String? commonViewport,
}) {
  final title = _escapeXml(page.title ?? '');
  final buffer = StringBuffer()
    ..write('<?xml version="1.0" encoding="utf-8"?>\n')
    ..write('<!DOCTYPE html>\n')
    ..write(
      '<html xmlns="http://www.w3.org/1999/xhtml" '
      'xml:lang="$language" lang="$language">\n<head>\n<meta charset="utf-8"/>\n',
    )
    ..write('<title>$title</title>\n');

  // In fixed-layout books foliate-js fits every section to its declared
  // viewport. Per-page sizes come from the page's own image when available,
  // otherwise from the book-wide (most common) viewport.
  if (fixedLayout) {
    final viewport =
        (page.imageWidth != null && page.imageHeight != null)
            ? 'width=${page.imageWidth},height=${page.imageHeight}'
            : commonViewport;
    if (viewport != null) {
      buffer.write('<meta name="viewport" content="$viewport"/>\n');
    }
  }

  for (final href in cssHrefs) {
    buffer.write(
      '<link rel="stylesheet" type="text/css" href="${_escapeAttr(href)}"/>\n',
    );
  }
  buffer.write('</head>\n');
  final bodyClass = fixedLayout && page.imageOnly
      ? 'image-page fixed-page'
      : page.imageOnly
          ? 'image-page'
          : '';
  buffer.write(
    '<body${bodyClass.isEmpty ? '' : ' class="$bodyClass"'}>\n'
    '${page.bodyHtml}\n</body>\n</html>\n',
  );
  return buffer.toString();
}

String _navXhtml(List<_Page> pages, String language) {
  final buffer = StringBuffer()
    ..write('<?xml version="1.0" encoding="utf-8"?>\n')
    ..write('<!DOCTYPE html>\n')
    ..write(
      '<html xmlns="http://www.w3.org/1999/xhtml" '
      'xmlns:epub="http://www.idpf.org/2007/ops" '
      'xml:lang="$language" lang="$language">\n<head>\n'
      '<meta charset="utf-8"/>\n<title>目录</title>\n</head>\n<body>\n'
      '<nav epub:type="toc" id="toc">\n<h1>目录</h1>\n<ol>\n',
    );
  for (final page in pages) {
    final label = page.title ?? '第 ${page.number + 1} 页';
    buffer.write(
      '<li><a href="Text/${page.fileName}">${_escapeXml(label)}</a></li>\n',
    );
  }
  buffer.write('</ol>\n</nav>\n</body>\n</html>\n');
  return buffer.toString();
}

String _ncx(List<_Page> pages, String title) {
  final buffer = StringBuffer()
    ..write('<?xml version="1.0" encoding="utf-8"?>\n')
    ..write(
      '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">\n',
    )
    ..write('  <head><meta name="dtb:uid" content="kindle-epub"/></head>\n')
    ..write('  <docTitle><text>${_escapeXml(title)}</text></docTitle>\n')
    ..write('  <navMap>\n');
  for (final page in pages) {
    final label = page.title ?? '第 ${page.number + 1} 页';
    buffer.write(
      '    <navPoint id="navPoint-${page.number + 1}" '
      'playOrder="${page.number + 1}">\n'
      '      <navLabel><text>${_escapeXml(label)}</text></navLabel>\n'
      '      <content src="Text/${page.fileName}"/>\n'
      '    </navPoint>\n',
    );
  }
  buffer.write('  </navMap>\n</ncx>\n');
  return buffer.toString();
}

String _imageMime(ImageFormat format) {
  switch (format) {
    case ImageFormat.jpeg:
      return 'image/jpeg';
    case ImageFormat.png:
      return 'image/png';
    case ImageFormat.gif:
      return 'image/gif';
    case ImageFormat.bmp:
      return 'image/bmp';
    case ImageFormat.svg:
      return 'image/svg+xml';
  }
}

String _fontMime(FontFormat format) {
  switch (format) {
    case FontFormat.ttf:
    case FontFormat.ttc:
      return 'application/font-sfnt';
    case FontFormat.otf:
      return 'application/vnd.ms-opentype';
    case FontFormat.unknown:
      return 'application/octet-stream';
  }
}

const _containerXml =
    '<?xml version="1.0" encoding="utf-8"?>\n'
    '<container version="1.0" '
    'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\n'
    '  <rootfiles>\n'
    '    <rootfile full-path="OEBPS/content.opf" '
    'media-type="application/oebps-package+xml"/>\n'
    '  </rootfiles>\n'
    '</container>\n';

const _baseCss = '''
@charset "utf-8";
html { -webkit-text-size-adjust: 100%; }
body {
  margin: 0;
  padding: 1.1em 1.4em;
  color: #2b2823;
  font-family: "Songti SC", "SimSun", "Noto Serif CJK SC", "Microsoft YaHei", serif;
  line-height: 1.8;
  word-break: break-word;
  overflow-wrap: anywhere;
}
body.image-page {
  margin: 0;
  padding: 0;
  background: #171717;
  text-align: center;
}
body.image-page p {
  margin: 0;
  padding: 0;
  line-height: 0;
  text-align: center;
  text-indent: 0;
}
body.image-page img {
  max-width: 100%;
  max-height: 96vh;
  width: auto;
  height: auto;
  object-fit: contain;
}
img { max-width: 100%; height: auto; }
p { margin: 0 0 0.6em; text-indent: 2em; text-align: justify; }
h1, h2, h3, h4, h5, h6 { line-height: 1.4; margin: 0.8em 0 0.5em; }
a { color: inherit; text-decoration: none; }
/* Fixed-layout picture books: the image fills the declared viewport exactly.
   foliate-js scales the whole viewport to fit the window, preserving ratio. */
body.fixed-page {
  margin: 0;
  padding: 0;
  width: 100%;
  height: 100%;
  background: #171717;
  overflow: hidden;
  display: flex;
  align-items: center;
  justify-content: center;
}
body.fixed-page img {
  display: block;
  width: 100%;
  height: 100%;
  max-width: none;
  max-height: none;
  object-fit: contain;
  margin: 0;
  padding: 0;
}
''';
