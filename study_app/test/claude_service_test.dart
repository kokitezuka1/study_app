import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/data/claude_service.dart';
import 'package:study_app/data/home_server.dart';

void main() {
  test('回答の前後に文章やコードブロックがあってもJSONを取り出す', () {
    final json = ClaudeService.parseJsonObject(
        'はい、作りました。\n```json\n{"score": 80, "feedback": "よくできています"}\n```');
    expect(json['score'], 80);
    expect(json['feedback'], 'よくできています');
  });

  test('JSONがない回答は分かりやすいエラーにする', () {
    expect(() => ClaudeService.parseJsonObject('すみません'),
        throwsA(isA<HomeServerException>()));
  });
}
