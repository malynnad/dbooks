import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive_io.dart';
import 'package:xml/xml.dart' as xml;

import 'book_documents.dart' show BookDocuments;
import 'local_import_options.dart';
import 'local_text_import.dart' show indexTextChapters;

/// 书籍制作支持的文件模式。混用 EPUB 与 TXT 不在此功能范围内：
/// 两种模式分别对应「多本 EPUB 合并」与「单本或多本 TXT 转 EPUB」。
enum EpubWorkshopMode { epub, txt }

/// 制作前的章节草稿，用于预览与编辑章节标题。
class WorkshopChapterDraft {
  const WorkshopChapterDraft({
    required this.volume,
    required this.title,
  });

  final String volume;
  final String title;
}

/// 只读解析所选文件的章节标题，顺序与最终生成的 EPUB 一致。
Future<List<WorkshopChapterDraft>> inspectWorkshopChapters(
  List<String> paths, {
  required EpubWorkshopMode mode,
  LocalImportOptions options = const LocalImportOptions(),
}) async {
  final drafts = <WorkshopChapterDraft>[];
  for (var i = 0; i < paths.length; i++) {
    final file = File(paths[i]);
    if (!await file.exists()) continue;
    final volumeName = _volumeName(paths[i], i);
    if (mode == EpubWorkshopMode.epub) {
      final entries = await _readEpub(file);
      for (final spine in entries.spine) {
        drafts.add(
          WorkshopChapterDraft(volume: volumeName, title: spine.title),
        );
      }
    } else {
      final text = BookDocuments.decodeDesktopText(await file.readAsBytes());
      await indexTextChapters(
        Stream.value(text),
        volumeName,
        options: options,
        saveChapter: (_, chapterTitle, _) {
          drafts.add(
            WorkshopChapterDraft(volume: volumeName, title: chapterTitle),
          );
        },
      );
    }
  }
  return drafts;
}

final _chapterHeading = RegExp(
  r'^(.*?)(第\s*[零〇一二三四五六七八九十百千万萬两兩0-9０-９]+\s*[章节節回幕话話])(\s*)(.*)$',
);

/// 统一章节标题格式：去掉编号前的书名/水印前缀与「第 N 章」中的多余空格，
/// 把「仙子破曲：第26章 玄阴」「第 18 章」规整为「第26章 玄阴」「第18章」。
List<String> normalizeWorkshopChapterTitles(List<String> titles) => [
      for (final raw in titles)
        () {
          final value = raw.trim();
          final match = _chapterHeading.firstMatch(value);
          if (match == null) return value;
          final head = match.group(2)!.replaceAll(RegExp(r'\s+'), '');
          final tail = match.group(4)!.trim();
          return tail.isEmpty ? head : '$head $tail';
        }(),
    ];

class EpubWorkshopMeta {
  const EpubWorkshopMeta({
    required this.title,
    this.author = '',
    this.description = '',
    this.language = 'zh-CN',
    this.coverPath,
  });

  final String title;
  final String author;
  final String description;
  final String language;
  final String? coverPath;
}

class EpubWorkshopResult {
  const EpubWorkshopResult({
    required this.outputPath,
    required this.volumes,
    required this.chapters,
  });

  final String outputPath;
  final int volumes;
  final int chapters;
}

/// 将多本 EPUB 按传入顺序合并，或将单本/多本 TXT 分章后合成一本 EPUB 3。
/// 每本输入文件成为结果书中的一卷，章节顺序与文件顺序一致。
/// [chapterTitles] 可覆盖目录及 TXT 正文中的章节标题，按最终章节顺序一一对应。
Future<EpubWorkshopResult> buildWorkshopEpub(
  List<String> paths, {
  required EpubWorkshopMode mode,
  required EpubWorkshopMeta meta,
  required String outputPath,
  LocalImportOptions options = const LocalImportOptions(),
  List<String>? chapterTitles,
  void Function(String message)? onProgress,
}) async {
  final minFiles = mode == EpubWorkshopMode.epub ? 2 : 1;
  if (paths.length < minFiles) {
    throw FormatException(
      '请至少选择 $minFiles 个${mode == EpubWorkshopMode.epub ? ' EPUB ' : ' TXT '}文件',
    );
  }
  final title = meta.title.trim();
  if (title.isEmpty || title.length > 160) {
    throw const FormatException('书名需要 1～160 个字');
  }

  final output = File(outputPath);
  await output.parent.create(recursive: true);
  final encoder = ZipFileEncoder()..create(outputPath);
  final chapters = <_ChapterRef>[];
  final resources = <_Resource>[];
  final files = <String, List<int>>{};
  var volumeCount = 0;
  var chapterId = 0;

  void addBytes(String name, List<int> data, {bool store = false}) {
    final file = ArchiveFile.bytes(name, data);
    if (store) file.compression = CompressionType.none;
    encoder.addArchiveFile(file);
  }

  try {
    // EPUB 规范要求 mimetype 为首个条目且不压缩。
    addBytes('mimetype', utf8.encode('application/epub+zip'), store: true);
    addBytes('META-INF/container.xml', utf8.encode(_containerXml));

    final cover = await _prepareCover(meta.coverPath);
    if (cover != null) {
      addBytes('OEBPS/cover.${cover.ext}', cover.bytes);
      addBytes('OEBPS/cover.xhtml', utf8.encode(_coverXhtml(cover)));
    }

    for (var i = 0; i < paths.length; i++) {
      final path = paths[i];
      final file = File(path);
      if (!await file.exists()) {
        throw FormatException('找不到文件：${file.path}');
      }
      final volumeName = _volumeName(path, i);
      onProgress?.call('正在处理第 ${i + 1}/${paths.length} 本：$volumeName');
      final volumePrefix = 'OEBPS/v${i + 1}/';

      if (mode == EpubWorkshopMode.epub) {
        final entries = await _readEpub(file);
        final base = entries.opfPath.contains('/')
            ? entries.opfPath.substring(0, entries.opfPath.lastIndexOf('/') + 1)
            : '';
        final copied = <String>{};
        for (final entry in entries.archive) {
          final name = entry.name;
          if (name.startsWith('META-INF/') ||
              name == 'mimetype' ||
              name == entries.opfPath ||
              name.endsWith('.opf') ||
              name.endsWith('.ncx')) {
            continue;
          }
          if (!name.startsWith(base)) continue;
          final relative = name.substring(base.length);
          if (relative.isEmpty || relative.endsWith('/')) continue;
          // 原书的导航文档不迁入，统一由合并后的 nav.xhtml 生成目录。
          if (entries.navPaths.contains(name)) continue;
          final bytes = entry.content as List<int>;
          final target = '$volumePrefix$relative';
          copied.add(relative);
          files[target] = bytes;
        }
        for (final spine in entries.spine) {
          final relative = spine.href;
          if (!copied.contains(relative)) continue;
          final raw = files['$volumePrefix$relative'];
          if (raw == null) continue;
          final source = _decodeXhtml(raw);
          final rewritten = _rewriteRelativeUrls(source, relative, copied);
          files['$volumePrefix$relative'] = utf8.encode(rewritten);
          final custom = _customTitle(chapterTitles, chapters.length);
          chapters.add(_ChapterRef(
            id: 'ch${++chapterId}',
            title: custom ?? spine.title,
            volume: volumeName,
            href: 'v${i + 1}/$relative',
          ));
        }
      } else {
        final bytes = await file.readAsBytes();
        final text = BookDocuments.decodeDesktopText(bytes);
        var index = 0;
        await indexTextChapters(
          Stream.value(text),
          volumeName,
          options: options,
          saveChapter: (_, chapterTitle, body) {
            index++;
            final fileName = 'v${i + 1}/ch$index.xhtml';
            final title = _customTitle(chapterTitles, chapters.length) ??
                chapterTitle;
            files['OEBPS/$fileName'] =
                utf8.encode(_chapterXhtml(title, body));
            chapters.add(_ChapterRef(
              id: 'ch${++chapterId}',
              title: title,
              volume: volumeName,
              href: fileName,
            ));
          },
        );
      }
      volumeCount++;
    }

    if (chapters.isEmpty) {
      throw const FormatException('没有可合并的章节，请检查所选文件');
    }

    final chapterPaths = {
      for (final ch in chapters) 'OEBPS/${ch.href}',
    };
    var resourceId = 0;
    for (final entry in files.entries) {
      addBytes(entry.key, entry.value);
      if (chapterPaths.contains(entry.key) ||
          entry.key == 'OEBPS/style.css') {
        continue;
      }
      resources.add(_Resource(
        id: 'r${++resourceId}',
        name: entry.key,
      ));
    }
    addBytes('OEBPS/style.css', utf8.encode(_styleCss));
    addBytes('OEBPS/nav.xhtml', utf8.encode(_navXhtml(chapters, meta.language)));
    addBytes(
      'OEBPS/content.opf',
      utf8.encode(
        _packageOpf(meta, chapters, resources, cover: cover),
      ),
    );
    return EpubWorkshopResult(
      outputPath: outputPath,
      volumes: volumeCount,
      chapters: chapters.length,
    );
  } finally {
    await encoder.close();
  }
}

class _ChapterRef {
  const _ChapterRef({
    required this.id,
    required this.title,
    required this.volume,
    required this.href,
  });

  final String id;
  final String title;
  final String volume;
  final String href;
}

class _Resource {
  const _Resource({
    required this.id,
    required this.name,
  });

  final String id;
  final String name;
}

class _Cover {
  const _Cover({required this.ext, required this.mime, required this.bytes});
  final String ext;
  final String mime;
  final List<int> bytes;
}

class _EpubEntries {
  const _EpubEntries({
    required this.archive,
    required this.opfPath,
    required this.navPaths,
    required this.spine,
  });

  final Archive archive;
  final String opfPath;
  final Set<String> navPaths;
  final List<({String href, String title})> spine;
}

Future<_EpubEntries> _readEpub(File file) async {
  final bytes = await file.readAsBytes();
  final archive = ZipDecoder().decodeBytes(bytes, verify: false);
  ArchiveFile? byName(String name) {
    for (final entry in archive) {
      if (entry.name == name) return entry;
    }
    return null;
  }

  final container = byName('META-INF/container.xml');
  if (container == null) {
    throw const FormatException('所选文件不是有效的 EPUB（缺少 container.xml）');
  }
  final containerDoc = xml.XmlDocument.parse(
    utf8.decode(container.content as List<int>, allowMalformed: true),
  );
  final rootfile = containerDoc.descendants
      .whereType<xml.XmlElement>()
      .firstWhere(
        (e) => e.name.local == 'rootfile' && e.getAttribute('full-path') != null,
        orElse: () =>
            throw const FormatException('EPUB 缺少 OPF 包文档路径'),
      );
  final opfPath = rootfile.getAttribute('full-path')!.replaceFirst(
    RegExp(r'^/'),
    '',
  );
  final opfFile = byName(opfPath);
  if (opfFile == null) {
    throw FormatException('EPUB 缺少包文档：$opfPath');
  }
  final base = opfPath.contains('/')
      ? opfPath.substring(0, opfPath.lastIndexOf('/') + 1)
      : '';
  final opf = xml.XmlDocument.parse(
    utf8.decode(opfFile.content as List<int>, allowMalformed: true),
  );
  final elements = opf.descendants.whereType<xml.XmlElement>().toList();
  final manifest = <String, ({String href, String mediaType, String props})>{};
  for (final item in elements.where((e) => e.name.local == 'item')) {
    final id = item.getAttribute('id');
    final href = item.getAttribute('href');
    if (id == null || href == null) continue;
    manifest[id] = (
      href: Uri.decodeComponent(href.replaceFirst(RegExp(r'^/'), '')),
      mediaType: item.getAttribute('media-type') ?? '',
      props: item.getAttribute('properties') ?? '',
    );
  }
  final navPaths = <String>{
    for (final item in manifest.values)
      if (item.props.split(' ').contains('nav') ||
          item.mediaType == 'application/x-dtbncx+xml')
        '$base${item.href}',
  };

  // 从 NCX / nav 中提取 href -> 标题的映射；缺失时回退到 XHTML <title>。
  final tocTitles = <String, String>{};
  final ncxRef = manifest.values
      .where((e) => e.mediaType == 'application/x-dtbncx+xml')
      .map((e) => '$base${e.href}')
      .firstOrNull;
  if (ncxRef != null) {
    final ncxFile = byName(ncxRef);
    if (ncxFile != null) {
      final ncx = xml.XmlDocument.parse(
        utf8.decode(ncxFile.content as List<int>, allowMalformed: true),
      );
      for (final point in ncx.descendants.whereType<xml.XmlElement>()) {
        if (point.name.local != 'navPoint') continue;
        final label = point.children
            .whereType<xml.XmlElement>()
            .firstWhere(
              (e) => e.name.local == 'navLabel',
              orElse: () => point,
            )
            .descendants
            .whereType<xml.XmlElement>()
            .firstWhere(
              (e) => e.name.local == 'text',
              orElse: () => point,
            )
            .innerText
            .trim();
        final content = point.children
            .whereType<xml.XmlElement>()
            .firstWhere(
              (e) => e.name.local == 'content',
              orElse: () => point,
            )
            .getAttribute('src');
        if (label.isNotEmpty && content != null) {
          final resolved = _resolveRelative(ncxRef, content);
          tocTitles[resolved] = label;
        }
      }
    }
  }
  final navRef = manifest.values
      .where((e) => e.props.split(' ').contains('nav'))
      .map((e) => '$base${e.href}')
      .firstOrNull;
  if (navRef != null) {
    final navFile = byName(navRef);
    if (navFile != null) {
      final nav = xml.XmlDocument.parse(
        utf8.decode(navFile.content as List<int>, allowMalformed: true),
      );
      for (final link in nav.descendants.whereType<xml.XmlElement>()) {
        if (link.name.local != 'a') continue;
        final href = link.getAttribute('href');
        final text = link.innerText.trim();
        if (href != null && text.isNotEmpty) {
          tocTitles[_resolveRelative(navRef, href)] = text;
        }
      }
    }
  }

  final spine = <({String href, String title})>[];
  for (final ref in elements.where((e) => e.name.local == 'itemref')) {
    if (ref.getAttribute('linear') == 'no') continue;
    final idref = ref.getAttribute('idref');
    final item = idref == null ? null : manifest[idref];
    if (item == null) continue;
    if (!item.mediaType.contains('xhtml') &&
        !item.mediaType.contains('html')) {
      continue;
    }
    final fullPath = '$base${item.href}';
    final title = tocTitles[fullPath] ??
        _xhtmlTitle(byName(fullPath)?.content as List<int>?);
    spine.add((href: item.href, title: title));
  }
  if (spine.isEmpty) {
    throw const FormatException('所选 EPUB 没有可合并的正文章节');
  }
  return _EpubEntries(
    archive: archive,
    opfPath: opfPath,
    navPaths: navPaths,
    spine: spine,
  );
}

String? _customTitle(List<String>? titles, int index) {
  if (titles == null || index >= titles.length) return null;
  final value = titles[index].trim();
  return value.isEmpty ? null : value;
}

String _xhtmlTitle(List<int>? bytes) {
  if (bytes == null) return '';
  final text = _decodeXhtml(bytes);
  final match = RegExp(
    r'<(?:title|h1|h2|h3)\b[^>]*>(.*?)</(?:title|h1|h2|h3)>',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(text);
  if (match == null) return '';
  final plain = match.group(1)!
      .replaceFirst(RegExp(r'<[^>]+>'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return plain.isEmpty
      ? ''
      : plain.length > 120
      ? plain.substring(0, 120)
      : plain;
}

String _decodeXhtml(List<int> bytes) {
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    final units = <int>[];
    for (var i = 2; i + 1 < bytes.length; i += 2) {
      units.add(bytes[i] | (bytes[i + 1] << 8));
    }
    return _stripBom(String.fromCharCodes(units));
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    final units = <int>[];
    for (var i = 2; i + 1 < bytes.length; i += 2) {
      units.add((bytes[i] << 8) | bytes[i + 1]);
    }
    return _stripBom(String.fromCharCodes(units));
  }
  return _stripBom(utf8.decode(bytes, allowMalformed: true));
}

String _stripBom(String text) =>
    text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF
        ? text.substring(1)
        : text;

/// 仅改写 href/src 的相对路径，其他 XHTML 结构原样保留，避免 DOM 序列化
/// 破坏自闭合标签或引入非标准命名空间。
String _rewriteRelativeUrls(String source, String baseFile, Set<String> copied) {
  return source.replaceAllMapped(
    RegExp(r'\b(href|src)\s*=\s*([\x22\x27])([^\x22\x27]+)\2',
        caseSensitive: false),
    (match) {
      final attr = match.group(1)!;
      final quote = match.group(2)!;
      final raw = match.group(3)!;
      final trimmed = raw.trim();
      final lower = trimmed.toLowerCase();
      if (trimmed.isEmpty ||
          lower.startsWith('#') ||
          lower.startsWith('http:') ||
          lower.startsWith('https:') ||
          lower.startsWith('data:') ||
          lower.startsWith('mailto:') ||
          lower.startsWith('javascript:')) {
        return match.group(0)!;
      }
      final split = trimmed.indexOf(RegExp(r'[?#]'));
      final pathPart = split < 0 ? trimmed : trimmed.substring(0, split);
      final suffix = split < 0 ? '' : trimmed.substring(split);
      var decoded = pathPart;
      try {
        decoded = Uri.decodeComponent(pathPart);
      } catch (_) {}
      final resolved = _resolveRelative(baseFile, decoded);
      if (!copied.contains(resolved)) return match.group(0)!;
      final relative = _relativePathFrom(baseFile, resolved);
      final encoded = relative.split('/').map(Uri.encodeComponent).join('/');
      return '$attr=$quote$encoded$suffix$quote';
    },
  );
}

String _resolveRelative(String baseFile, String ref) {
  final clean = ref.replaceFirst(RegExp(r'^/'), '');
  final dir = baseFile.contains('/')
      ? baseFile.substring(0, baseFile.lastIndexOf('/'))
      : '';
  return _posixNormalize('$dir/$clean');
}

/// 计算从 baseFile 所在目录到 target（相对 OPF 根目录）的相对路径。
String _relativePathFrom(String baseFile, String target) {
  final dir = baseFile.contains('/')
      ? baseFile.substring(0, baseFile.lastIndexOf('/'))
      : '';
  final dirParts = dir.isEmpty ? const <String>[] : dir.split('/');
  final targetParts = target.split('/');
  var common = 0;
  while (common < dirParts.length &&
      common < targetParts.length &&
      dirParts[common] == targetParts[common]) {
    common++;
  }
  return [
    ...List.filled(dirParts.length - common, '..'),
    ...targetParts.skip(common),
  ].join('/');
}

String _posixNormalize(String path) {
  final parts = <String>[];
  for (final segment in path.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      if (parts.isNotEmpty) parts.removeLast();
      continue;
    }
    parts.add(segment);
  }
  return parts.join('/');
}

String _volumeName(String path, int index) {
  final base = path.replaceAll('\\', '/').split('/').last;
  final name = base.replaceFirst(RegExp(r'\.(epub|txt)$', caseSensitive: false), '');
  return name.trim().isEmpty ? '第 ${index + 1} 卷' : name;
}

Future<_Cover?> _prepareCover(String? path) async {
  if (path == null || path.isEmpty) return null;
  final file = File(path);
  if (!await file.exists()) {
    throw const FormatException('封面图片不存在，请重新选择');
  }
  final ext = file.path.split('.').last.toLowerCase();
  if (ext != 'jpg' && ext != 'jpeg' && ext != 'png' &&
      ext != 'webp' && ext != 'gif') {
    throw const FormatException('封面仅支持 JPG、PNG、WebP、GIF 图片');
  }
  var bytes = await file.readAsBytes();
  var targetExt = ext == 'jpeg' ? 'jpg' : ext;
  var mime = switch (targetExt) {
    'jpg' => 'image/jpeg',
    'png' => 'image/png',
    'webp' => 'image/webp',
    'gif' => 'image/gif',
    _ => 'image/jpeg',
  };
  // WebP / GIF 在部分手机端阅读器里无法识别封面，统一转为 PNG 提高兼容性。
  if (targetExt == 'webp' || targetExt == 'gif') {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final encoded =
          await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      codec.dispose();
      final data = encoded?.buffer.asUint8List();
      if (data != null && data.isNotEmpty) {
        bytes = data;
        targetExt = 'png';
        mime = 'image/png';
      }
    } catch (_) {
      // 转换失败时保留原图片格式。
    }
  }
  return _Cover(ext: targetExt, mime: mime, bytes: bytes);
}

String _escape(String value) =>
    const HtmlEscape(HtmlEscapeMode.element).convert(value);

String _escapeAttr(String value) =>
    const HtmlEscape(HtmlEscapeMode.attribute).convert(value);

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
      '<link rel="stylesheet" type="text/css" href="../style.css"/>\n'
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

/// 扁平目录：每个输入文件不再单独嵌套成「卷名 / N 项」分组，
/// 避免手机端目录把卷名显示成一条额外条目。
String _navXhtml(List<_ChapterRef> chapters, String language) {
  final buffer = StringBuffer()
    ..write('<?xml version="1.0" encoding="utf-8"?>\n')
    ..write('<!DOCTYPE html>\n')
    ..write(
      '<html xmlns="http://www.w3.org/1999/xhtml" '
      'xmlns:epub="http://www.idpf.org/2007/ops" '
      'xml:lang="${_escapeAttr(language)}" lang="${_escapeAttr(language)}">\n'
      '<head>\n<meta charset="utf-8"/>\n<title>目录</title>\n'
      '</head>\n<body>\n<nav epub:type="toc" id="toc">\n<h1>目录</h1>\n<ol>\n',
    );
  for (final chapter in chapters) {
    final label = chapter.title.trim().isEmpty ? '正文' : chapter.title;
    buffer.write(
      '<li><a href="${_escapeAttr(chapter.href)}">${_escape(label)}</a></li>\n',
    );
  }
  buffer.write('</ol>\n</nav>\n</body>\n</html>\n');
  return buffer.toString();
}

String _coverXhtml(_Cover cover) =>
    '<?xml version="1.0" encoding="utf-8"?>\n'
    '<!DOCTYPE html>\n'
    '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN" lang="zh-CN">\n'
    '<head>\n<meta charset="utf-8"/>\n<title>封面</title>\n'
    '<style>html,body{margin:0;padding:0;height:100%;}'
    'body{display:flex;align-items:center;justify-content:center;background:#fff;}'
    'img{max-width:100%;max-height:100%;object-fit:contain;}</style>\n'
    '</head>\n<body>\n'
    '<img src="cover.${cover.ext}" alt="封面"/>\n'
    '</body>\n</html>\n';

String _packageOpf(
  EpubWorkshopMeta meta,
  List<_ChapterRef> chapters,
  List<_Resource> resources, {
  required _Cover? cover,
}) {
  final now = DateTime.now().toUtc().toIso8601String();
  final modified = '${now.substring(0, 19)}Z';
  final identifier =
      'urn:uuid:${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}';
  final language = meta.language.trim().isEmpty ? 'zh-CN' : meta.language.trim();
  final buffer = StringBuffer()
    ..write('<?xml version="1.0" encoding="utf-8"?>\n')
    ..write(
      '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
      'unique-identifier="book-id" xml:lang="${_escapeAttr(language)}">\n'
      '  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\n'
      '    <dc:identifier id="book-id">${_escape(identifier)}</dc:identifier>\n'
      '    <dc:title>${_escape(meta.title.trim())}</dc:title>\n'
      '    <dc:language>${_escape(language)}</dc:language>\n',
    );
  if (meta.author.trim().isNotEmpty) {
    buffer.write('    <dc:creator>${_escape(meta.author.trim())}</dc:creator>\n');
  }
  if (meta.description.trim().isNotEmpty) {
    buffer.write(
      '    <dc:description>${_escape(meta.description.trim())}</dc:description>\n',
    );
  }
  buffer.write('    <meta property="dcterms:modified">$modified</meta>\n');
  if (cover != null) {
    buffer.write('    <meta name="cover" content="cover-image"/>\n');
  }
  buffer.write('  </metadata>\n  <manifest>\n');
  buffer.write(
    '    <item id="nav" href="nav.xhtml" '
    'media-type="application/xhtml+xml" properties="nav"/>\n'
    '    <item id="css" href="style.css" media-type="text/css"/>\n',
  );
  if (cover != null) {
    buffer.write(
      '    <item id="cover-image" href="cover.${cover.ext}" '
      'media-type="${_escapeAttr(cover.mime)}" properties="cover-image"/>\n'
      '    <item id="cover-page" href="cover.xhtml" '
      'media-type="application/xhtml+xml"/>\n',
    );
  }
  for (final chapter in chapters) {
    buffer.write(
      '    <item id="${chapter.id}" href="${_escapeAttr(chapter.href)}" '
      'media-type="application/xhtml+xml"/>\n',
    );
  }
  for (final res in resources) {
    buffer.write(
      '    <item id="${res.id}" href="${_escapeAttr(res.name.substring(6))}" '
      'media-type="${_mimeOf(res.name)}"/>\n',
    );
  }
  buffer.write('  </manifest>\n  <spine>\n');
  // linear="no"：封面页可被阅读器识别，但不进入主线章节（合并 EPUB 时也会被忽略）。
  if (cover != null) {
    buffer.write('    <itemref idref="cover-page" linear="no"/>\n');
  }
  for (final chapter in chapters) {
    buffer.write('    <itemref idref="${chapter.id}"/>\n');
  }
  buffer.write('  </spine>\n');
  if (cover != null) {
    buffer.write(
      '  <guide>\n'
      '    <reference type="cover" title="封面" href="cover.xhtml"/>\n'
      '  </guide>\n',
    );
  }
  buffer.write('</package>\n');
  return buffer.toString();
}

String _mimeOf(String name) {
  final ext = name.split('.').last.toLowerCase();
  return switch (ext) {
    'css' => 'text/css',
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'svg' => 'image/svg+xml',
    'woff' => 'font/woff',
    'woff2' => 'font/woff2',
    'ttf' => 'font/ttf',
    'otf' => 'font/otf',
    'js' => 'text/javascript',
    'xhtml' || 'html' || 'htm' => 'application/xhtml+xml',
    'xml' || 'ncx' => 'application/xml',
    'mp3' => 'audio/mpeg',
    'mp4' => 'video/mp4',
    _ => 'application/octet-stream',
  };
}
