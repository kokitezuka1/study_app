import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/home_sync_api.dart';
import 'package:study_app/data/home_sync_engine.dart';

void main() {
  test('JSONの指紋は、キーの順番と 1.0 / 1 の書き方の違いに左右されない', () {
    expect(
      jsonFingerprint({'b': 1.0, 'a': [2, {'y': 3.5, 'x': 0}]}),
      jsonFingerprint({'a': [2.0, {'x': 0.0, 'y': 3.5}], 'b': 1}),
    );
    expect(jsonFingerprint({'a': 1}), isNot(jsonFingerprint({'a': 2})));
  });

  test('行IDはノート・ページごとに決まった15文字になる', () {
    final id = HomeSyncApi.recordId('p:page-1');
    expect(id, hasLength(15));
    expect(RegExp(r'^[a-z0-9]+$').hasMatch(id), isTrue);
    expect(HomeSyncApi.recordId('p:page-1'), id);
    expect(HomeSyncApi.recordId('p:page-2'), isNot(id));
  });

  test('ノート情報はページの中身を除き、ページの並びだけを持つ', () {
    final meta = HomeSyncEngine.metaOf({
      'id': 'n',
      'title': 't',
      'updated': '2026-10-03T00:00:00.000',
      'pages': [
        {'id': 'p1', 'strokes': []},
        {'id': 'p2', 'strokes': []},
      ],
    });
    expect(meta['pageIds'], ['p1', 'p2']);
    expect(meta.containsKey('pages'), isFalse);
    expect(meta.containsKey('updated'), isFalse);
    expect(meta['title'], 't');
  });
}
