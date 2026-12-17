import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

/// `<u>text</u>` inline HTML for underlined text in notes (Markdown has no underline syntax). GFM leaves inline HTML
/// as literal text, so the parser turns a `<u>…</u>` pair into a `u` element that the renderer styles with an
/// underline; an unclosed `<u>` stays literal text.
class UnderlineSyntax extends md.InlineSyntax {
  UnderlineSyntax() : super(r'<u>((?:(?!</?u>).)+?)</u>', startCharacter: 0x3C);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final inner = match[1]!;
    parser.addNode(md.Element('u', inner.isEmpty ? const [] : parser.document.parseInline(inner)));
    return true;
  }
}

final _underlineSyntax = UnderlineSyntax();

/// The extension set the notes renderer uses: GitHub-flavoured Markdown plus [UnderlineSyntax].
final noteMarkdownExtensionSet = md.ExtensionSet(
  md.ExtensionSet.gitHubFlavored.blockSyntaxes,
  [_underlineSyntax, ...md.ExtensionSet.gitHubFlavored.inlineSyntaxes],
);

/// Renders a `<u>…</u>` element from [UnderlineSyntax] as underlined text, keeping other inline formatting inside it
/// (`**bold**`, `*italic*`, `` `code` ``). The renderer's style sheet is rebuilt on merge and cannot carry a custom
/// tag style, so the tag is handled by a builder instead; the returned [Text] merges into the paragraph like any other
/// text run.
class UnderlineBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final base = (parentStyle ?? Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
        .copyWith(decoration: TextDecoration.underline);
    // The renderer flattens the returned Text's direct children into the paragraph and merges the root style over
    // each child's own style, so the root stays empty and every leaf span carries the full style itself.
    return Text.rich(TextSpan(children: _spansFor(element.children ?? const [], base, context)));
  }
}

/// The inline spans [nodes] stand for inside an underline, with [style] as the base.
List<InlineSpan> _spansFor(List<md.Node> nodes, TextStyle style, BuildContext context) {
  final spans = <InlineSpan>[];
  for (final node in nodes) {
    if (node is md.Text) {
      spans.add(TextSpan(text: node.text, style: style));
    } else if (node is md.Element) {
      switch (node.tag) {
        case 'strong':
          spans.addAll(_spansFor(node.children ?? const [], style.merge(const TextStyle(fontWeight: FontWeight.bold)), context));
        case 'em':
          spans.addAll(_spansFor(node.children ?? const [], style.merge(const TextStyle(fontStyle: FontStyle.italic)), context));
        case 'del':
          spans.addAll(_spansFor(
            node.children ?? const [],
            style.copyWith(decoration: TextDecoration.combine([TextDecoration.underline, TextDecoration.lineThrough])),
            context,
          ));
        case 'code':
          spans.addAll(_spansFor(
            node.children ?? const [],
            style.merge(const TextStyle(fontFamily: 'monospace')),
            context,
          ));
        case 'u':
          spans.addAll(_spansFor(node.children ?? const [], style.copyWith(decoration: TextDecoration.underline), context));
        case 'br':
          spans.add(TextSpan(text: '\n', style: style));
        default:
          spans.addAll(_spansFor(node.children ?? [md.Text(node.textContent)], style, context));
      }
    }
  }
  return spans;
}

final noteMarkdownBuilders = <String, MarkdownElementBuilder>{'u': UnderlineBuilder()};
