import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/models/models.dart';

void main() {
  test('モデルのJSON往復変換', () {
    final doc = StudyDocument(
      id: newId(),
      title: 'テスト',
      subject: '英語',
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      pages: [
        StudyPage(
          id: newId(),
          imageKey: 'img1',
          imageWidth: 1600,
          imageHeight: 2100,
          handwrittenText: '手書きの検索語',
          originalImageKey: 'original-img',
          backgroundTemplateStyle: 'grid',
          backgroundSpacingMm: 12,
          layerSettings: PageLayerSettings(
            visible: {PageLayer.images: false},
            locked: {PageLayer.handwriting: true},
          ),
          questionMarkers: [
            QuestionMarker(
              id: newId(),
              rect: const Rect.fromLTWH(10, 20, 200, 80),
              question: 'ここを確認する',
            ),
          ],
          strokes: [
            Stroke(
              id: newId(),
              color: 0xFF000000,
              width: 4,
              isMarker: false,
              points: const [Offset(-120, -80), Offset(1700, 2200)],
              shape: StrokeShape.arrow,
            ),
          ],
        ),
      ],
      vocabulary: [
        VocabularyEntry(
          id: newId(),
          word: 'photosynthesis',
          meaning: '光合成',
          createdAt: DateTime.now(),
        ),
      ],
      studyGuides: [
        StudyGuide(
          id: 'page-guide',
          content: '# ページガイド',
          createdAt: DateTime(2026, 1, 2),
          scope: StudyGuideScope.page,
          pageIndex: 0,
        ),
      ],
    );
    final restored = StudyDocument.fromJson(doc.toJson());
    expect(restored.id, doc.id);
    expect(restored.title, 'テスト');
    expect(restored.pages.length, 1);
    expect(restored.pages.first.imageWidth, 1600);
    expect(restored.pages.first.freeboardExpansion, 0);
    expect(restored.pages.first.handwrittenText, '手書きの検索語');
    expect(restored.pages.first.originalImageKey, 'original-img');
    expect(restored.pages.first.backgroundTemplateStyle, 'grid');
    expect(restored.pages.first.backgroundSpacingMm, 12);
    expect(
      restored.pages.first.layerSettings.isVisible(PageLayer.images),
      isFalse,
    );
    expect(
      restored.pages.first.layerSettings.isLocked(PageLayer.handwriting),
      isTrue,
    );
    expect(restored.pages.first.questionMarkers.single.question, 'ここを確認する');
    expect(restored.pages.first.strokes.single.points.first,
        const Offset(-120, -80));
    expect(restored.pages.first.strokes.single.shape, StrokeShape.arrow);
    expect(restored.vocabulary.single.meaning, '光合成');
    expect(restored.studyGuides.single.scope, StudyGuideScope.page);
    expect(restored.studyGuides.single.pageIndex, 0);
    expect(restored.studyGuides.single.scopeLabel, '1ページ目');
  });

  test('拡張率キーのない旧ページは従来の18%を維持する', () {
    final json = StudyPage(
      id: 'legacy-page',
      imageKey: 'legacy-image',
      imageWidth: 1600,
      imageHeight: 2100,
    ).toJson()
      ..remove('boardExpansion');

    final restored = StudyPage.fromJson(json);
    expect(restored.freeboardExpansion, 0.18);
  });

  test('対象情報のない旧学習ガイドは全ページとして復元する', () {
    final restored = StudyGuide.fromJson({
      'id': 'legacy-guide',
      'content': '# 旧ガイド',
      'created': '2026-01-01T00:00:00.000',
    });
    expect(restored.scope, StudyGuideScope.document);
    expect(restored.scopeLabel, '全ページ');
  });
}
