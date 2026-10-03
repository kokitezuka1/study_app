import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../models/models.dart';

/// AIが生成した学習ガイド(Markdown)を表示するだけの画面。
class StudyGuideScreen extends StatelessWidget {
  const StudyGuideScreen({super.key, required this.guide});

  final StudyGuide guide;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('学習ガイド（${guide.scopeLabel}）')),
      body: Markdown(
        data: guide.content,
        padding: const EdgeInsets.all(20),
      ),
    );
  }
}
