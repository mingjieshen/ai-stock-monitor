import 'package:material_ui/material_ui.dart';

import '../../skills/presentation/markdown_view.dart';
import '../data/help_content.dart';

/// In-app help & usage documentation rendered from [helpDocument].
class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('帮助与使用说明')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        child: MarkdownView(markdown: helpDocument, scrollable: false),
      ),
    );
  }
}
