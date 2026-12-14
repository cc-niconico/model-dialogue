import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import 'chat_selection.dart';

class ReplyMarkdown extends StatelessWidget {
  const ReplyMarkdown({super.key, required this.text, required this.onLink});

  final String text;
  final ValueChanged<String> onLink;

  @override
  Widget build(BuildContext context) => ChatSelection(
    child: MarkdownBody(
      data: text,
      fitContent: true,
      extensionSet: md.ExtensionSet.gitHubFlavored,
      blockSyntaxes: const [_DisplayMath()],
      inlineSyntaxes: [
        _InlineMath(r'\\\((.+?)\\\)', 0x5c),
        _InlineMath(
          r'(?<!\$)\$(?![\s$])((?:\\.|[^\\$\r\n])+?)(?<!\s)\$(?![\d$])',
          0x24,
        ),
      ],
      builders: {
        'inline-math': _MathBuilder(display: false),
        'display-math': _MathBuilder(display: true),
      },
      styleSheet: MarkdownStyleSheet(
        p: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.55),
        a: const TextStyle(color: accentColor),
      ),
      onTapLink: (_, href, _) {
        if (href != null) onLink(href);
      },
      imageBuilder: (_, title, alt) => Text(alt ?? title ?? '图片'),
    ),
  );
}

class _InlineMath extends md.InlineSyntax {
  _InlineMath(super.pattern, int first) : super(startCharacter: first);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.text('inline-math', match[1]!));
    return true;
  }
}

class _DisplayMath extends md.BlockSyntax {
  const _DisplayMath();

  static final _opening = RegExp(r'^ {0,3}(\\\[|\$\$)');
  static final _codeFence = RegExp(r'^ {0,3}(?:\x60{3,}|~{3,})');

  @override
  RegExp get pattern => _opening;

  int? _lastLine(md.BlockParser parser) {
    final match = pattern.firstMatch(parser.current.content);
    if (match == null) return null;
    final close = match[1] == r'\[' ? r'\]' : r'$$';
    for (var index = 0; ; index++) {
      final line = parser.peek(index)?.content;
      if (line == null || _codeFence.hasMatch(line)) return null;
      final text = (index == 0 ? line.substring(match.end) : line).trimRight();
      if (text.endsWith(close)) return index;
      if (index > 0 && pattern.hasMatch(line)) return null;
    }
  }

  @override
  bool canParse(md.BlockParser parser) => _lastLine(parser) != null;

  @override
  md.Node parse(md.BlockParser parser) {
    final end = _lastLine(parser)!;
    final opening = pattern.firstMatch(parser.current.content)!;
    final lines = <String>[];
    for (var i = 0; i <= end; i++) {
      var line = parser.current.content;
      if (i == 0) line = line.substring(opening.end);
      if (i == end) {
        line = line.trimRight();
        line = line.substring(0, line.length - 2);
      }
      lines.add(line);
      parser.advance();
    }
    return md.Element.text('display-math', lines.join('\n').trim());
  }
}

class _MathBuilder extends MarkdownElementBuilder {
  _MathBuilder({required this.display});
  final bool display;

  @override
  bool isBlockElement() => display;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final tex = element.textContent;
    final formula = Math.tex(
      tex,
      mathStyle: display ? MathStyle.display : MathStyle.text,
      textStyle: parentStyle ?? Theme.of(context).textTheme.bodyLarge,
      onErrorFallback: (_) => Text(tex),
    );
    return Semantics(
      label: tex,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: (MediaQuery.sizeOf(context).width - 70)
              .clamp(80, 690)
              .toDouble(),
        ),
        child: SingleChildScrollView(
          padding: display
              ? const EdgeInsets.symmetric(vertical: 5)
              : EdgeInsets.zero,
          scrollDirection: Axis.horizontal,
          child: formula,
        ),
      ),
    );
  }
}
