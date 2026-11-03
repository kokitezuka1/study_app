import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/agenda_service.dart';
import 'package:study_app/data/class_questions.dart';

void main() {
  test('今日のタスクの項目は、向いている時間と授業の振り返りの id を読む', () {
    final item = AgendaItem.fromJson({
      'id': 'p1-1',
      'task': '【授業】加法定理の tan の式を教科書p.120で読み直す',
      'when': '帰宅後',
      'class_question': 'q1',
    }, 'x');
    expect(item.when, '帰宅後');
    expect(item.classQuestion, 'q1');
    expect(const AgendaBlock(id: 'p1', slot: '最優先', kind: 'must').isPriority,
        isTrue);
    expect(const AgendaBlock(id: 'b1', slot: '朝', kind: 'morning').isPriority,
        isFalse);
  });

  test('授業でわからなかったことは、ノートのページごと保存して読み戻せる', () {
    const q = ClassQuestion(
        id: 'q1',
        text: 'tan の加法定理',
        subject: '数学Ⅱ',
        date: '2026-10-28',
        noteId: 'n1',
        page: 2,
        at: 5);
    final back = ClassQuestion.fromJson(q.toJson())!;
    expect(back.text, 'tan の加法定理');
    expect(back.page, 2);
    expect(back.resolved, isFalse);
    expect(back.copyWith(resolved: true).resolved, isTrue);
  });
}
