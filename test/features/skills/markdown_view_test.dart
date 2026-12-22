import 'package:flutter_test/flutter_test.dart';

import 'package:ai_stock_monitor/features/skills/presentation/markdown_view.dart';

void main() {
  group('MarkdownView.stripFrontmatter', () {
    test('removes a leading YAML frontmatter block', () {
      const input = '''
---
name: stock-analysis
description: 技能说明
---

# 标题

正文内容
''';
      final stripped = MarkdownView.stripFrontmatter(input);
      expect(stripped, isNot(contains('name: stock-analysis')));
      expect(stripped, startsWith('# 标题'));
      expect(stripped, contains('正文内容'));
    });

    test('removes frontmatter closed by ...', () {
      const input = '---\na: 1\n...\n正文';
      expect(MarkdownView.stripFrontmatter(input), '正文');
    });

    test('keeps plain markdown untouched', () {
      const input = '# 直接标题\n\n段落';
      expect(MarkdownView.stripFrontmatter(input), input);
    });

    test('keeps a horizontal rule that is not frontmatter', () {
      const input = '正文\n\n---\n\n后续';
      expect(MarkdownView.stripFrontmatter(input), input);
    });

    test('handles empty and unclosed-frontmatter input', () {
      expect(MarkdownView.stripFrontmatter(''), '');
      const unclosed = '---\na: 1\n没有结束标记';
      expect(MarkdownView.stripFrontmatter(unclosed), unclosed);
    });
  });
}
