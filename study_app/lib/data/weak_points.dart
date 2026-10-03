import 'dart:typed_data';

import '../models/models.dart';
import 'repository.dart';

/// 間違えた回数が多い付箋を含む1ページ分のデータ。
class WeakPage {
  WeakPage({required this.page, required this.stickers, required this.bytes});

  final StudyPage page;
  final List<Sticker> stickers;
  final Uint8List bytes;
}

/// ドキュメント内で、間違えた回数(wrongCount)が1回以上ある付箋を含む
/// ページを画像バイト列付きで集める。苦手エクスポート・AI分析の両方から使う。
Future<List<WeakPage>> collectWeakPages(
    StudyDocument doc, StudyRepository repo) async {
  final result = <WeakPage>[];
  for (final page in doc.pages) {
    final weak = page.stickers.where((s) => s.wrongCount > 0).toList()
      ..sort((a, b) => b.wrongCount.compareTo(a.wrongCount));
    if (weak.isEmpty) continue;
    final bytes = await repo.ensureImageBytes(page.imageKey);
    if (bytes == null) continue;
    result.add(WeakPage(page: page, stickers: weak, bytes: bytes));
  }
  return result;
}
