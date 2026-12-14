import 'dart:convert';
import 'dart:io' show ZLibCodec;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'chat_models.dart';

class OfficeDocument {
  OfficeDocument._(this._files);

  factory OfficeDocument.read(List<int> bytes, AttachmentKind kind) {
    final directory = ZipDirectory.read(InputStream(bytes));
    final files = {
      for (final entry in directory.fileHeaders) entry.filename: ?entry.file,
    };
    final mainPart = switch (kind) {
      AttachmentKind.docx => 'word/document.xml',
      AttachmentKind.xlsx => 'xl/workbook.xml',
      AttachmentKind.pptx => 'ppt/presentation.xml',
      _ => throw ArgumentError.value(kind),
    };
    if (!files.containsKey('[Content_Types].xml') ||
        !files.containsKey(mainPart)) {
      throw const FormatException('文件结构与扩展名不符');
    }
    return OfficeDocument._(files);
  }

  final Map<String, ZipFile> _files;

  String? excerpt(AttachmentKind kind) {
    final lines = switch (kind) {
      AttachmentKind.docx => _paragraphs(_xml('word/document.xml')),
      AttachmentKind.xlsx => _sheetRows(),
      AttachmentKind.pptx => _numberedParts(
        'ppt/slides/slide',
      ).take(3).expand((path) => _paragraphs(_xml(path))),
      _ => const <String>[],
    };
    final text = lines
        .where((line) => line.trim().isNotEmpty)
        .take(40)
        .join('\n');
    return text.isEmpty ? null : text;
  }

  List<String> _numberedParts(String prefix) {
    final pattern = RegExp('^${RegExp.escape(prefix)}([0-9]+)\\.xml\$');
    final matches = [for (final path in _files.keys) ?pattern.firstMatch(path)]
      ..sort(
        (a, b) => a.group(1)!.length == b.group(1)!.length
            ? a.group(1)!.compareTo(b.group(1)!)
            : a.group(1)!.length.compareTo(b.group(1)!.length),
      );
    return matches.map((match) => match.group(0)!).toList();
  }

  Iterable<String> _sheetRows() sync* {
    final firstSheet = _numberedParts('xl/worksheets/sheet').firstOrNull;
    if (firstSheet == null) return;
    final shared = _elements(
      _xml('xl/sharedStrings.xml'),
      'si',
    ).map(_text).toList();
    for (final row in _elements(_xml(firstSheet), 'row').take(20)) {
      yield row.childElements
          .where((cell) => cell.name.local == 'c')
          .take(12)
          .map((cell) {
            final value = _elements(cell, 'v').firstOrNull?.innerText ?? '';
            return switch (cell.getAttribute('t')) {
              's' =>
                shared.elementAtOrNull(int.tryParse(value) ?? shared.length) ??
                    '',
              'inlineStr' => _text(cell),
              _ => value,
            };
          })
          .join('  ·  ');
    }
  }

  static Iterable<String> _paragraphs(XmlNode? node) =>
      _elements(node, 'p').map(_text);

  static String _text(XmlNode node) =>
      _elements(node, 't').map((text) => text.innerText).join();

  static Iterable<XmlElement> _elements(XmlNode? node, String name) =>
      node?.descendantElements.where((item) => item.name.local == name) ??
      const [];

  XmlDocument? _xml(String path) {
    final file = _files[path];
    final compressed = file?.rawContent?.toUint8List();
    if (file == null || compressed == null || (file.flags & 1) != 0) {
      return null;
    }
    if ((file.uncompressedSize ?? 0) > _PreviewBytes.limit) return null;
    final output = _PreviewBytes();
    switch (file.compressionMethod) {
      case ZipFile.zipCompressionStore:
        output.add(compressed);
      case ZipFile.zipCompressionDeflate:
        ZLibCodec(raw: true).decoder.startChunkedConversion(output)
          ..add(compressed)
          ..close();
      default:
        return null;
    }
    return XmlDocument.parse(utf8.decode(output.bytes.takeBytes()));
  }
}

class _PreviewBytes implements Sink<List<int>> {
  static const limit = 1024 * 1024;
  final bytes = BytesBuilder();

  @override
  void add(List<int> data) {
    if (bytes.length + data.length > limit) {
      throw const FormatException('正文超出预览大小');
    }
    bytes.add(data);
  }

  @override
  void close() {}
}
