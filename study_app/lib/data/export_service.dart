import 'dart:io';

import '../models/models.dart';
import 'repository.dart';
import 'weak_points.dart';

/// 苦手分析エクスポートの結果。
class WeakPointExport {
  WeakPointExport({
    required this.folderPath,
    required this.prompt,
    required this.imageCount,
  });

  final String folderPath;
  final String prompt;
  final int imageCount;
}

/// 間違えが多い付箋を含むページ画像とプロンプトを書き出す。
/// Claude.ai や NotebookLM に手動でアップロードして使うことを想定している。
/// デスクトップ専用(dart:io を使うため Web からは呼ばない)。
class ExportService {
  Future<WeakPointExport?> exportWeakPoints(
      StudyDocument doc, StudyRepository repo) async {
    final weakPages = await collectWeakPages(doc, repo);
    if (weakPages.isEmpty) return null;

    final home = Platform.environment['HOME'];
    if (home == null) return null;
    final stamp =
        DateTime.now().toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final safeTitle = doc.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final dir = Directory('$home/Desktop/プリントノート_苦手分析/$safeTitle-$stamp');
    await dir.create(recursive: true);

    final buf = StringBuffer()
      ..writeln(
          '以下は「${doc.title}」(${doc.subject.isEmpty ? "教科未設定" : doc.subject}) の苦手分析用データです。')
      ..writeln('添付した画像は、暗記アプリで付箋(隠して覚える範囲)を付けたページのうち、')
      ..writeln('特に間違えた回数が多い付箋があるものです。')
      ..writeln('画像を見て隠されている範囲の内容を読み取り、同じ範囲を対象にした類似の練習問題を')
      ..writeln('日本語で5問程度作成してください。可能であれば解答も付けてください。')
      ..writeln()
      ..writeln('--- 各ページの苦手箇所 ---');

    for (var i = 0; i < weakPages.length; i++) {
      final w = weakPages[i];
      final filename = 'page_${i + 1}.jpg';
      await File('${dir.path}/$filename').writeAsBytes(w.bytes);
      buf.writeln('[$filename]');
      for (final s in w.stickers) {
        final label = s.label.isEmpty ? '(ラベル未設定)' : s.label;
        buf.writeln('  - $label: 不正解 ${s.wrongCount}回 / 正解 ${s.correctCount}回');
      }
    }

    final prompt = buf.toString();
    await File('${dir.path}/prompt.txt').writeAsString(prompt);

    return WeakPointExport(
      folderPath: dir.path,
      prompt: prompt,
      imageCount: weakPages.length,
    );
  }
}
