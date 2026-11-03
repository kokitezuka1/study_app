import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/ios_integration_service.dart';

void main() {
  test('ウィジェットに「次にやること」と進み具合を渡す', () {
    final map = IosWidgetSnapshot(
      totalNotes: 3,
      totalPages: 10,
      dueReviews: 2,
      streakDays: 5,
      updatedAt: DateTime.utc(2026, 10, 5),
      recentNotes: const [],
      agenda: const IosAgendaSnapshot(
        slot: '3限 世界史(内職)',
        subject: '世界史',
        task: '問題ノートを解く',
        time: '10:50',
        done: 4,
        total: 20,
      ),
    ).toMap();
    expect(map['agenda'], {
      'slot': '3限 世界史(内職)',
      'subject': '世界史',
      'task': '問題ノートを解く',
      'time': '10:50',
      'done': 4,
      'total': 20,
    });
    final withoutAgenda = IosWidgetSnapshot(
      totalNotes: 0,
      totalPages: 0,
      dueReviews: 0,
      streakDays: 0,
      updatedAt: DateTime.utc(2026),
      recentNotes: const [],
    ).toMap();
    expect(withoutAgenda.containsKey('agenda'), isFalse);
  });

  test('ウィジェットを押すと、今日の予定を開く', () {
    expect(IosQuickAction.tryParse('agenda'), IosQuickAction.agenda);
    expect(
        IosQuickAction.tryParse({'action': 'agenda'}), IosQuickAction.agenda);
  });
}
