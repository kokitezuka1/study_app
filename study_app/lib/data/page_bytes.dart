import 'dart:typed_data';

import '../models/models.dart';
import 'repository.dart';

/// 指定したページの画像バイト列をまとめて取得する。
/// weak_points.dartのcollectWeakPagesと違い、付箋の正誤条件では絞り込まない
/// (記述問題の生成は付箋の有無に関係なく任意のページを対象にできるため)。
Future<List<Uint8List>> collectPageBytes(
    List<StudyPage> pages, StudyRepository repo) async {
  final result = <Uint8List>[];
  for (final page in pages) {
    final bytes = await repo.ensureImageBytes(page.imageKey);
    if (bytes != null) result.add(bytes);
  }
  return result;
}
