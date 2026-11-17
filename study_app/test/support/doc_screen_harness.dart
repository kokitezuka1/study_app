import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:provider/provider.dart';
import 'package:study_app/data/pencil_input_service.dart';
import 'package:study_app/data/repository.dart';
import 'package:study_app/models/models.dart';
import 'package:study_app/screens/document_screen.dart';
import 'package:study_app/state/library_provider.dart';

class HarnessRepo extends StudyRepository {
  @override
  Stream<List<StudyDocument>> watchAll() => Stream.value(const []);
  @override
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() => Stream.value(const []);
  @override
  Future<String> saveImage(Uint8List bytes, {bool sync = true}) async => 'k';
  @override
  Future<void> save(StudyDocument doc) async {}
  @override
  Future<Uint8List?> ensureImageBytes(String key) async => null;
  @override
  Uint8List? imageBytes(String key) => null;
}

StudyDocument harnessDoc(
        {int pages = 3, String title = 'テストノート', String id = 'doc-h'}) =>
    StudyDocument(
      id: id,
      title: title,
      subject: '',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      pages: [
        for (var i = 0; i < pages; i++)
          StudyPage(
              id: 'p$i', imageKey: 'k$i', imageWidth: 800, imageHeight: 1100),
      ],
    );

Future<void> initHarnessHive() async {
  Hive.init(Directory.systemTemp.createTempSync('hive').path);
  await Hive.openBox<dynamic>('settings');
}

Future<void> pumpDocumentScreen(
  WidgetTester tester,
  StudyDocument doc, {
  Size size = const Size(1180, 820),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final repo = HarnessRepo();
  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<StudyRepository>.value(value: repo),
      ChangeNotifierProvider<LibraryProvider>(
          create: (_) => LibraryProvider(repo)),
      Provider<PencilInputService>.value(value: PencilInputService.inMemory()),
    ],
    child: MaterialApp(home: DocumentScreen(doc: doc)),
  ));
  await tester.pump(const Duration(milliseconds: 300));
}
