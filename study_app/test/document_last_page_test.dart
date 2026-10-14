import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/state/document_controller.dart';

class _Repository extends StudyRepository {
  @override
  Future<void> save(StudyDocument doc) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ノートを閉じて開き直すと、最後に開いていたページから開く', () async {
    final dir = await Directory.systemTemp.createTemp('last_page');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>('settings');
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });
    final now = DateTime(2026, 10, 13);
    StudyPage page(String id) =>
        StudyPage(id: id, imageKey: 'k', imageWidth: 300, imageHeight: 200);
    final doc = StudyDocument(
      id: 'doc',
      title: 'ノート',
      subject: '',
      createdAt: now,
      updatedAt: now,
      pages: [page('a'), page('b'), page('c')],
    );
    expect(DocumentController.lastPageOf(doc), 0);
    final ctrl = DocumentController(_Repository(), doc,
        pencilInput: PencilInputService.inMemory(pencilDetected: true));
    ctrl.setPageIndex(2);
    ctrl.dispose();
    expect(DocumentController.lastPageOf(doc), 2);
    // ページの順番が変わっても、同じページを開く。
    doc.pages.insert(0, page('new'));
    expect(DocumentController.lastPageOf(doc), 3);
  });
}
