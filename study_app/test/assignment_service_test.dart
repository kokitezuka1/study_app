import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/assignment_service.dart';

void main() {
  test('PocketBaseの行を問題として読む(契約 SERVER.md 3.1)', () {
    final a = Assignment.fromRecord({
      'id': 'abc123def456ghi',
      'assignment_id': '2026-10-05_eigo_quiz',
      'kind': 'quiz_prep',
      'subject': '英語',
      'title': '',
      'for_date': '2026-10-04',
      'due': '2026-10-05',
      'source': {
        'ranges': ['ターゲット1900 1151-1250'],
        'books': ['GE Vintage p.250-265'],
      },
      'status': 'graded',
      'problem_key': 'assignments/2026-10-05_eigo_quiz/problems.pdf',
      'answer_key': 'assignments/2026-10-05_eigo_quiz/answers.pdf',
      'note_id': 'n1',
      'answer_keys': ['assignments/x/submit-1/p01.png'],
      'result': {
        'score': 8,
        'total': 10,
        'items': [
          {'no': 1, 'correct': true, 'tag': '語彙', 'comment': ''},
        ],
        'weak_tags': ['語法'],
      },
    })!;

    expect(a.recordId, 'abc123def456ghi');
    expect(a.displayTitle, '英語 小テスト対策');
    expect(a.rangeText, 'ターゲット1900 1151-1250、GE Vintage p.250-265');
    expect(a.score, 8);
    expect(a.total, 10);
    expect(a.weakTags, ['語法']);
    expect(a.answerKeys, ['assignments/x/submit-1/p01.png']);
    expect(a.todo, isFalse);

    // キャッシュに書いて読み戻しても同じ。
    final back = Assignment.fromRecord(a.toRecord())!;
    expect(back.score, 8);
    expect(back.noteId, 'n1');
    expect(back.source['books'], ['GE Vintage p.250-265']);
  });

  test('消された行・IDのない行は読まない。空の結果は未採点扱い', () {
    expect(Assignment.fromRecord({'assignment_id': 'x', 'deleted': true}), isNull);
    expect(Assignment.fromRecord({'title': 'idなし'}), isNull);
    final a = Assignment.fromRecord(
        {'id': 'r', 'assignment_id': 'x', 'result': {}, 'status': ''})!;
    expect(a.result, isNull);
    expect(a.status, 'new');
    expect(a.todo, isTrue);
  });

  test('提出画像のkeyは提出ごとに変わり、ページ順に並ぶ', () {
    expect(
      AssignmentService.submissionKey('2026-10-05_eigo_quiz', 1700, 0),
      'assignments/2026-10-05_eigo_quiz/submit-1700/p01.png',
    );
    expect(
      AssignmentService.submissionKey('a', 1701, 11),
      'assignments/a/submit-1701/p12.png',
    );
  });
}
