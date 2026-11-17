import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';

class _Repository extends StudyRepository {
  @override
  Future<String> saveImage(Uint8List bytes, {bool sync = true}) async => 'img';

  @override
  Future<void> save(StudyDocument doc) async {}
}

StudyDocument _doc() {
  final now = DateTime(2026, 10, 15);
  return StudyDocument(
    id: 'd',
    title: '画像メモ',
    subject: '',
    createdAt: now,
    updatedAt: now,
    pages: [
      StudyPage(id: 'p', imageKey: 'k', imageWidth: 1000, imageHeight: 1400)
    ],
  );
}

void main() {
  test('画像メモの回転は保存・読み込みで保たれ、回した形で当たり判定する', () {
    final note = ImageNote(
        id: 'n',
        rect: const Rect.fromLTWH(0, 0, 200, 20),
        imageKey: 'k',
        rotation: 90);
    final back = ImageNote.fromJson(note.toJson());
    expect(back.rotation, 90);
    // 横長の画像を90°回すと縦長になる: 中心の真上は当たり、右端は外れる。
    expect(back.contains(const Offset(100, -80)), isTrue);
    expect(back.contains(const Offset(190, 10)), isFalse);
    // 回していない画像は、回転を保存しない(古い版と同じ形)。
    expect(
        ImageNote(id: 'x', rect: Rect.zero, imageKey: 'k')
            .toJson()
            .containsKey('rotation'),
        isFalse);
  });

  test('画像は縦横比を保って枠に収め、回転は取り消せる', () async {
    final ctrl = DocumentController(_Repository(), _doc(),
        pencilInput: PencilInputService.inMemory());
    addTearDown(ctrl.dispose);
    final page = ctrl.currentPage;
    final png = Uint8List.fromList(
        image.encodePng(image.Image(width: 400, height: 100)));
    final note = (await ctrl.addImageNote(
        page, const Rect.fromLTWH(100, 100, 400, 400), png))!;
    expect(note.rect.width / note.rect.height, closeTo(4, 0.01));
    expect(note.rect.center, const Offset(300, 300));

    ctrl.rotateImageNote(note, 90);
    expect(note.rotation, 90);
    ctrl.undo();
    expect(note.rotation, 0);
  });
}
