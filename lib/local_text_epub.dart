import 'dart:convert';

import 'package:archive/archive_io.dart';

import 'local_import_options.dart';
import 'local_text_import.dart';

/// Packages a decoded TXT stream as a minimal EPUB 3 archive so the Windows
/// WebView2 reader can paginate it with epub.js like any other book.
///
/// Chapters are streamed straight into the ZIP: only one chapter body is held
/// in memory at a time, so large TXT files do not spike memory.
Future<List<String>> writeTextAsEpub(
  Stream<String> text, {
  required String title,
  required String outputPath,
  LocalImportOptions options = const LocalImportOptions(),
}) async {
  final encoder = ZipFileEncoder()..create(outputPath);
  final titles = <String>[];
  var count = 0;

  void addBytes(String name, List<int> data, {bool store = false}) {
    final file = ArchiveFile.bytes(name, data);
    if (store) file.compression = CompressionType.none;
    encoder.addArchiveFile(file);
  }

  try {
    addBytes('mimetype', utf8.encode('application/epub+zip'), store: true);
    addBytes('META-INF/container.xml', utf8.encode(_containerXml));

    await indexTextChapters(
      text,
      '$title.txt',
      options: options,
      saveChapter: (index, chapterTitle, body) {
        count = index;
        titles.add(chapterTitle);
        addBytes(
          'OEBPS/ch$index.xhtml',
          utf8.encode(_chapterXhtml(chapterTitle, body)),
        );
      },
    );

    addBytes('OEBPS/style.css', utf8.encode(_styleCss));
    addBytes('OEBPS/nav.xhtml', utf8.encode(_navXhtml(titles)));
    addBytes('OEBPS/content.opf', utf8.encode(_packageOpf(title, count)));
  } finally {
    await encoder.close();
  }
  return titles;
}

String _escape(String value) =>
    const HtmlEscape(HtmlEscapeMode.element).convert(value);

const _containerXml =
    '<?xml version="1.0" encoding="utf-8"?>\n'
    '<container version="1.0" '
    'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\n'
    '  <rootfiles>\n'
    '    <rootfile full-path="OEBPS/content.opf" '
    'media-type="application/oebps-package+xml"/>\n'
    '  </rootfiles>\n'
    '</container>\n';

const _styleCss = '''
@charset "utf-8";
html { -webkit-text-size-adjust: 100%; }
body {
  margin: 0;
  padding: 0;
  color: #2b2823;
  font-family: "Songti SC", "SimSun", "Noto Serif CJK SC", "Microsoft YaHei", serif;
  line-height: 1.85;
  word-break: break-word;
  overflow-wrap: anywhere;
}
h2.chapter-title {
  margin: 1.4em 2.2em 1.2em;
  font-size: 1.22em;
  font-weight: 600;
  text-align: center;
  letter-spacing: 0.06em;
  line-height: 1.6;
}
p {
  margin: 0 2.2em 0.55em;
  text-indent: 2em;
  text-align: justify;
}
body > p:first-child { margin-top: 1.4em; }
''';

String _chapterXhtml(String chapterTitle, String body) {
  final buffer = StringBuffer()
    ..write('<?xml version="1.0" encoding="utf-8"?>\n')
    ..write('<!DOCTYPE html>\n')
    ..write(
      '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN" '
      'lang="zh-CN">\n<head>\n<meta charset="utf-8"/>\n',
    )
    ..write('<title>${_escape(chapterTitle)}</title>\n')
    ..write(
      '<link rel="stylesheet" type="text/css" href="style.css"/>\n'
      '</head>\n<body>\n',
    );
  final heading = chapterTitle.trim();
  if (heading.isNotEmpty) {
    buffer.write('<h2 class="chapter-title">${_escape(heading)}</h2>\n');
  }
  for (final paragraph in body.split('\n\n')) {
    final value = paragraph.trim();
    if (value.isEmpty) continue;
    buffer.write('<p>${_escape(value)}</p>\n');
  }
  buffer.write('</body>\n</html>\n');
  return buffer.toString();
}

String _navXhtml(List<String> titles) {
  final buffer = StringBuffer()
    ..write('<?xml version="1.0" encoding="utf-8"?>\n')
    ..write('<!DOCTYPE html>\n')
    ..write(
      '<html xmlns="http://www.w3.org/1999/xhtml" '
      'xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN" '
      'lang="zh-CN">\n<head>\n<meta charset="utf-8"/>\n<title>目录</title>\n'
      '</head>\n<body>\n<nav epub:type="toc" id="toc">\n<h1>目录</h1>\n<ol>\n',
    );
  for (var i = 0; i < titles.length; i++) {
    final label = titles[i].trim().isEmpty ? '第 ${i + 1} 章' : titles[i];
    buffer.write(
      '<li><a href="ch${i + 1}.xhtml">${_escape(label)}</a></li>\n',
    );
  }
  buffer.write('</ol>\n</nav>\n</body>\n</html>\n');
  return buffer.toString();
}

String _packageOpf(String title, int chapters) {
  final now = DateTime.now().toUtc().toIso8601String();
  final modified = '${now.substring(0, 19)}Z';
  final identifier =
      'urn:txt:${title.hashCode.toRadixString(16)}:${chapters.toString().padLeft(6, '0')}';
  final buffer = StringBuffer()
    ..write('<?xml version="1.0" encoding="utf-8"?>\n')
    ..write(
      '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
      'unique-identifier="book-id" xml:lang="zh-CN">\n'
      '  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\n'
      '    <dc:identifier id="book-id">$identifier</dc:identifier>\n'
      '    <dc:title>${_escape(title)}</dc:title>\n'
      '    <dc:language>zh-CN</dc:language>\n'
      '    <dc:creator>本地导入</dc:creator>\n'
      '    <meta property="dcterms:modified">$modified</meta>\n'
      '  </metadata>\n'
      '  <manifest>\n'
      '    <item id="nav" href="nav.xhtml" '
      'media-type="application/xhtml+xml" properties="nav"/>\n'
      '    <item id="css" href="style.css" media-type="text/css"/>\n',
    );
  for (var i = 1; i <= chapters; i++) {
    buffer.write(
      '    <item id="ch$i" href="ch$i.xhtml" '
      'media-type="application/xhtml+xml"/>\n',
    );
  }
  buffer.write('  </manifest>\n  <spine>\n');
  for (var i = 1; i <= chapters; i++) {
    buffer.write('    <itemref idref="ch$i"/>\n');
  }
  buffer.write('  </spine>\n</package>\n');
  return buffer.toString();
}
