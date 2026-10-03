import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/image_sync.dart';
import 'package:study_app/models/models.dart';

void main() {
  test('Firestore上限以下のチャンクへ分割して元バイト列へ復元できる', () {
    final bytes = Uint8List.fromList(List.generate(
      cloudImageChunkSize * 2 + 17,
      (index) => index % 251,
    ));

    final chunks = splitCloudImage(bytes);
    final restored = joinCloudImage(chunks, expectedLength: bytes.length);

    expect(chunks, hasLength(3));
    expect(chunks.first.length, cloudImageChunkSize);
    expect(chunks.last.length, 17);
    expect(restored, bytes);
  });

  test('不足した画像チャンクは成功扱いにしない', () {
    final chunks = [
      Uint8List.fromList([1, 2, 3])
    ];

    expect(
      () => joinCloudImage(chunks, expectedLength: 4),
      throwsFormatException,
    );
  });

  test('Apple SDKがList<dynamic>で返すBlobもバイト列へ復元できる', () {
    final dynamicBytes = <dynamic>[0, 127, 255];

    expect(normalizeCloudImageBytes(dynamicBytes),
        Uint8List.fromList([0, 127, 255]));
    expect(normalizeCloudImageBytes(<dynamic>[0, 256]), isNull);
    expect(normalizeCloudImageBytes(<dynamic>[0, '1']), isNull);
  });

  test('ページ・元背景・配置画像を重複なく同期対象へ含める', () {
    final now = DateTime(2026, 7, 20);
    final document = StudyDocument(
      id: 'document',
      title: '写真同期',
      subject: '',
      createdAt: now,
      updatedAt: now,
      pages: [
        StudyPage(
          id: 'page',
          imageKey: 'background',
          imageWidth: 100,
          imageHeight: 200,
          originalImageKey: 'original',
          imageNotes: [
            ImageNote(
              id: 'note-1',
              rect: const Rect.fromLTWH(0, 0, 10, 10),
              imageKey: 'placed',
            ),
            ImageNote(
              id: 'note-2',
              rect: const Rect.fromLTWH(10, 10, 10, 10),
              imageKey: 'background',
            ),
          ],
        ),
      ],
    );

    expect(
      referencedImageKeys(document),
      {'background', 'original', 'placed'},
    );
  });

  test('主要画像形式のContent-Typeをマジックバイトから判定する', () {
    expect(
      imageContentType(
          Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])),
      'image/png',
    );
    expect(
      imageContentType(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])),
      'image/jpeg',
    );
    expect(
      imageContentType(Uint8List.fromList(
          [0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50])),
      'image/webp',
    );
  });
}
