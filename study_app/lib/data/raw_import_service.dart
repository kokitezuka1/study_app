import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'repository.dart';

/// 他の端末から送られたzip(RawExportServiceが書き出したもの)を読み込み、
/// 新しいプリントとして復元する。
class RawImportService {
  /// zipファイルを選んで復元する。キャンセル時はnull。
  Future<StudyDocument?> importZip(StudyRepository repo) async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return null;

    final file = picked.files.single;
    // iCloud等のクラウドプロバイダ経由だと withData:true でも bytes が
    // null で返ることがあるため、その場合は path から読み直す。
    var bytes = file.bytes;
    if (bytes == null && !kIsWeb && file.path != null) {
      bytes = await File(file.path!).readAsBytes();
    }
    if (bytes == null) {
      throw Exception('選択したzipを読み込めませんでした');
    }
    return restoreFromZip(bytes, repo);
  }

  /// zipのバイト列からプリントを復元して保存する。
  /// ドキュメントIDと画像キーはすべて新規に振り直すので、同じzipを
  /// 何度読み込んでも既存のプリントを上書きしない。
  Future<StudyDocument> restoreFromZip(
      Uint8List zipBytes, StudyRepository repo) async {
    final archive = ZipDecoder().decodeBytes(zipBytes);

    Map<String, dynamic>? docJson;
    final images = <String, Uint8List>{}; // 旧imageKey -> バイト列
    for (final f in archive.files) {
      if (!f.isFile) continue;
      if (f.name == 'document.json') {
        docJson = jsonDecode(utf8.decode(f.content as List<int>))
            as Map<String, dynamic>;
      } else if (f.name.startsWith('images/')) {
        final name = f.name.substring('images/'.length);
        final dot = name.lastIndexOf('.');
        final key = dot < 0 ? name : name.substring(0, dot);
        images[key] = Uint8List.fromList(f.content as List<int>);
      }
    }
    if (docJson == null) {
      throw Exception('プリントのデータ(document.json)が入っていません');
    }

    // JSONの段階でIDと画像キーを振り直してから復元する。
    final keyMap = <String, String>{for (final k in images.keys) k: newId()};
    docJson['id'] = newId();
    for (final p in (docJson['pages'] as List? ?? [])) {
      final page = (p as Map).cast<String, dynamic>();
      final img = page['img'] as String?;
      if (img != null && keyMap.containsKey(img)) {
        page['img'] = keyMap[img];
      }
      final original = page['originalImageKey'] as String?;
      if (original != null && keyMap.containsKey(original)) {
        page['originalImageKey'] = keyMap[original];
      }
      for (final n in (page['imageNotes'] as List? ?? [])) {
        final note = (n as Map).cast<String, dynamic>();
        final k = note['imageKey'] as String?;
        if (k != null && keyMap.containsKey(k)) {
          note['imageKey'] = keyMap[k];
        }
      }
    }

    final doc = StudyDocument.fromJson(docJson);
    for (final e in images.entries) {
      await repo.saveImageWithKey(keyMap[e.key]!, e.value,
          sync: doc.syncEnabled);
    }

    await repo.save(doc);
    return doc;
  }
}
