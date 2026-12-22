import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:material_ui/material_ui.dart';

/// Renders skill markdown (SKILL.md content, LLM-produced frameworks) as a
/// formatted document instead of raw text.
///
/// Strips the YAML frontmatter (`---` … `---`) that SKILL.md files carry so
/// metadata is not shown as a heading, then renders the body with
/// [MarkdownBody] (headings, lists, tables, code blocks).
class MarkdownView extends StatelessWidget {
  const MarkdownView({
    super.key,
    required this.markdown,
    this.fontSize = 13,
    this.scrollable = true,
  });

  final String markdown;

  /// Base font size; body/heading styles scale relative to it.
  final double fontSize;

  /// Whether the rendered content scrolls inside a bounded parent.
  final bool scrollable;

  /// Removes the leading `---` frontmatter block when present.
  static String stripFrontmatter(String raw) {
    var text = raw.trim();
    if (text.startsWith('---')) {
      final firstBreak = text.indexOf('\n');
      if (firstBreak >= 0) {
        final rest = text.substring(firstBreak + 1);
        final closing = _frontmatterEnd(rest);
        if (closing >= 0) {
          text = rest.substring(closing).trim();
        }
      }
    }
    return text;
  }

  /// Finds the end of a frontmatter block: the index just after the next
  /// line that is exactly `---` (or `...`). Returns `-1` when unclosed.
  static int _frontmatterEnd(String text) {
    final lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line == '---' || line == '...') {
        var offset = 0;
        for (var j = 0; j <= i; j++) {
          offset += lines[j].length + 1;
        }
        return offset;
      }
    }
    return -1;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final body = stripFrontmatter(markdown);
    final scheme = theme.colorScheme;
    // Built manually because this project renders with `material_ui`, whose
    // ThemeData is not Flutter's material ThemeData expected by
    // `MarkdownStyleSheet.fromTheme`.
    final styleSheet = MarkdownStyleSheet(
      p: theme.textTheme.bodyMedium?.copyWith(fontSize: fontSize),
      h1: theme.textTheme.titleLarge?.copyWith(
        fontSize: fontSize + 8,
        fontWeight: FontWeight.w700,
      ),
      h2: theme.textTheme.titleMedium?.copyWith(
        fontSize: fontSize + 6,
        fontWeight: FontWeight.w700,
      ),
      h3: theme.textTheme.titleSmall?.copyWith(
        fontSize: fontSize + 4,
        fontWeight: FontWeight.w600,
      ),
      h4: theme.textTheme.titleSmall?.copyWith(
        fontSize: fontSize + 2,
        fontWeight: FontWeight.w600,
      ),
      h5: theme.textTheme.bodyMedium?.copyWith(
        fontSize: fontSize + 1,
        fontWeight: FontWeight.w600,
      ),
      h6: theme.textTheme.bodyMedium?.copyWith(fontSize: fontSize),
      listBullet: theme.textTheme.bodyMedium?.copyWith(fontSize: fontSize),
      blockquote: theme.textTheme.bodyMedium?.copyWith(
        fontSize: fontSize,
        color: scheme.onSurfaceVariant,
      ),
      blockquoteDecoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      code: theme.textTheme.bodySmall?.copyWith(
        fontSize: fontSize - 1,
        backgroundColor: scheme.surfaceContainerHighest,
      ),
      codeblockDecoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      tableHead: theme.textTheme.bodyMedium?.copyWith(
        fontSize: fontSize,
        fontWeight: FontWeight.w600,
      ),
      tableBody: theme.textTheme.bodyMedium?.copyWith(fontSize: fontSize),
      tableBorder: TableBorder.all(color: scheme.outlineVariant),
      tableCellsPadding: const EdgeInsets.symmetric(
        horizontal: 8,
        vertical: 5,
      ),
    );
    final widget = MarkdownBody(
      data: body,
      selectable: true,
      styleSheet: styleSheet,
    );
    if (!scrollable) {
      return widget;
    }
    return SingleChildScrollView(child: widget);
  }
}
