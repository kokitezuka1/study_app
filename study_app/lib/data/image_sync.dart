import 'dart:typed_data';

import '../models/models.dart';

/// Firestoreの1ドキュメント上限(約1MiB)を十分下回る画像チャンクサイズ。
///
/// Firestore SDKのBlobやフィールド名などのオーバーヘッドを含めても余裕があり、
/// 1回のWriteBatchが10MiBを超えないように複数バッチへ分けて送信できる。
const cloudImageChunkSize = 700 * 1024;

/// 壊れた／第三者が作ったmanifestで過大なメモリ確保を行わないための上限。
const maxCloudImageBytes = 64 * 1024 * 1024;

/// 1画像が使用できるチャンク数の上限。
const maxCloudImageChunks =
    (maxCloudImageBytes + cloudImageChunkSize - 1) ~/ cloudImageChunkSize;

/// ページ背景、テンプレート変更前の元画像、配置画像を重複なく列挙する。
Set<String> referencedImageKeys(StudyDocument document) {
  final keys = <String>{};
  for (final page in document.pages) {
    keys.add(page.imageKey);
    final original = page.originalImageKey;
    if (original != null && original.isNotEmpty) keys.add(original);
    for (final note in page.imageNotes) {
      keys.add(note.imageKey);
    }
  }
  keys.removeWhere((key) => key.isEmpty);
  return keys;
}

List<Uint8List> splitCloudImage(Uint8List bytes) {
  if (bytes.isEmpty) throw const FormatException('画像データが空です');
  if (bytes.length > maxCloudImageBytes) {
    throw const FormatException('同期できる画像サイズの上限を超えています');
  }
  return [
    for (var offset = 0; offset < bytes.length; offset += cloudImageChunkSize)
      Uint8List.sublistView(
        bytes,
        offset,
        (offset + cloudImageChunkSize).clamp(0, bytes.length),
      ),
  ];
}

Uint8List joinCloudImage(
  List<Uint8List> chunks, {
  required int expectedLength,
}) {
  if (expectedLength <= 0 || expectedLength > maxCloudImageBytes) {
    throw const FormatException('画像manifestのサイズが不正です');
  }
  if (chunks.isEmpty || chunks.length > maxCloudImageChunks) {
    throw const FormatException('画像manifestのチャンク数が不正です');
  }
  final actualLength = chunks.fold<int>(0, (sum, chunk) => sum + chunk.length);
  if (actualLength != expectedLength) {
    throw const FormatException('画像チャンクが不足または破損しています');
  }
  final result = Uint8List(expectedLength);
  var offset = 0;
  for (final chunk in chunks) {
    result.setRange(offset, offset + chunk.length, chunk);
    offset += chunk.length;
  }
  return result;
}

/// FirestoreのApple SDKがBlobを`List<dynamic>`に変換して返す経路と、
/// 通常の`Uint8List`の両方を、検証済みのバイト列へ正規化する。
Uint8List? normalizeCloudImageBytes(Object? value) {
  if (value is Uint8List) return value;
  if (value is! List) return null;

  final bytes = Uint8List(value.length);
  for (var index = 0; index < value.length; index++) {
    final byte = value[index];
    if (byte is! int || byte < 0 || byte > 255) return null;
    bytes[index] = byte;
  }
  return bytes;
}

String imageContentType(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return 'image/png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38) {
    return 'image/gif';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'image/webp';
  }
  if (bytes.length >= 12 &&
      bytes[4] == 0x66 &&
      bytes[5] == 0x74 &&
      bytes[6] == 0x79 &&
      bytes[7] == 0x70) {
    final brand = String.fromCharCodes(bytes.sublist(8, 12)).toLowerCase();
    if (const {'heic', 'heix', 'hevc', 'hevx', 'heif', 'mif1'}
        .contains(brand)) {
      return 'image/heic';
    }
    if (brand == 'avif') return 'image/avif';
  }
  // 既存Storageルールが image/* のみを許可するため、判定不能な旧画像も
  // 従来互換のJPEGとして扱う。画像の実バイト列自体は変更しない。
  return 'image/jpeg';
}
