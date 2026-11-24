import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/flashcards.dart';

void main() {
  test('部分の番号は1から数えて出し、日付で分けた束は日付で出す', () {
    expect(const CardRange(deck: 'wc', by: 'part', from: 0, to: 0).describe(null),
        'wc 1');
    expect(const CardRange(deck: 'wc', by: 'part', from: 2, to: 4).describe(null),
        'wc 3–5');
    expect(
        const CardRange(
                deck: 'kobun-daily', by: 'part', from: 20261124, to: 20261124)
            .describe(null),
        'kobun-daily 11/24');
  });
}
