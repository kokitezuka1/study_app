import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/notification_service.dart';

void main() {
  test('起動時はApple系OSの通知権限を要求しない', () {
    final settings = NotificationService.initializationSettings;

    for (final darwin in [settings.iOS, settings.macOS]) {
      expect(darwin, isNotNull);
      expect(darwin!.requestAlertPermission, isFalse);
      expect(darwin.requestBadgePermission, isFalse);
      expect(darwin.requestSoundPermission, isFalse);
    }
  });
}
