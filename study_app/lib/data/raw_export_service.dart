import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../models/models.dart';
import 'image_sync.dart';
import 'repository.dart';

/// ドキュメントのメタデータ(JSON)と関連画像をまとめたzipを作る。
/// バックアップや他アプリへの移行用の生データ書き出し。
class RawExportService {
  Future<Uint8List> buildZip(StudyDocument doc, StudyRepository repo) async {
    final archive = Archive();

    final jsonBytes =
        utf8.encode(const JsonEncoder.withIndent('  ').convert(doc.toJson()));
    archive.addFile(ArchiveFile('document.json', jsonBytes.length, jsonBytes));

    for (final key in referencedImageKeys(doc)) {
      final bytes = await repo.ensureImageBytes(key);
      if (bytes == null) {
        throw StateError('書き出しに必要な画像を取得できませんでした: $key');
      }
      final ext = _extensionFor(bytes);
      archive.addFile(ArchiveFile('images/$key.$ext', bytes.length, bytes));
    }

    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  /// 画像のバイト列は保存経路によってJPEG圧縮を経ていない場合があるため、
  /// マジックバイトから実際の形式を判定する(誤った拡張子にならないように)。
  String _extensionFor(Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'png';
    }
    return 'jpg';
  }
}
