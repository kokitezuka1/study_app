import 'repository.dart';
import 'home_sync_api.dart';

/// チャットのAIが作るカード1枚の下書き。
class ChatCardDraft {
  const ChatCardDraft({
    required this.front,
    required this.back,
    this.point = '',
    this.kind = 'qa',
    this.choices = const [],
  });

  final String front;
  final String back;
  final String point;

  /// word / qa / choice
  final String kind;
  final List<String> choices;

  static const kinds = {'word', 'qa', 'choice'};

  static ChatCardDraft? fromJson(Object? raw) {
    if (raw is! Map) return null;
    String str(String k) => raw[k] is String ? (raw[k] as String).trim() : '';
    final front = str('front');
    final back = str('back').isNotEmpty ? str('back') : str('answer');
    if (front.isEmpty || back.isEmpty) return null;
    final choices = [
      for (final c
          in raw['choices'] is List ? raw['choices'] as List : const [])
        if ('$c'.trim().isNotEmpty) '$c'.trim(),
    ];
    final kind = kinds.contains(str('kind'))
        ? str('kind')
        : choices.length >= 2
            ? 'choice'
            : 'qa';
    return ChatCardDraft(
      front: front,
      back: back,
      point: str('point'),
      kind: kind,
      choices: kind == 'choice' ? choices : const [],
    );
  }

  Map<String, dynamic> toJson() => {
        'front': front,
        'back': back,
        if (point.isNotEmpty) 'point': point,
        'kind': kind,
        if (choices.isNotEmpty) 'choices': choices,
      };
}

/// チャットのAIが作る問題1問の下書き。
class ChatProblemDraft {
  const ChatProblemDraft(
      {required this.q, required this.answer, this.explanation = ''});

  final String q;
  final String answer;
  final String explanation;

  static ChatProblemDraft? fromJson(Object? raw) {
    if (raw is! Map) return null;
    String str(String k) => raw[k] is String ? (raw[k] as String).trim() : '';
    final q = str('q').isNotEmpty ? str('q') : str('question');
    if (q.isEmpty || str('answer').isEmpty) return null;
    return ChatProblemDraft(
        q: q, answer: str('answer'), explanation: str('explanation'));
  }

  Map<String, dynamic> toJson() => {
        'q': q,
        'answer': answer,
        if (explanation.isNotEmpty) 'explanation': explanation,
      };
}

/// カードを入れた結果(取り消すときに使う)。
class ChatCardsResult {
  const ChatCardsResult(
      {required this.deckId,
      required this.deckTitle,
      required this.ids,
      this.skipped = 0});

  final String deckId;
  final String deckTitle;

  /// 今回入れたカードの id。
  final List<String> ids;

  /// 同じ表面がすでにあって入れなかった数。
  final int skipped;
}

/// 問題を入れた結果(取り消すときに使う)。
class ChatProblemsResult {
  const ChatProblemsResult(
      {required this.assignmentId,
      required this.recordId,
      required this.title,
      required this.count});

  final String assignmentId;
  final String recordId;
  final String title;
  final int count;
}

/// 家のサーバーへの書き込み口。テストでは差し替える。
abstract class ChatEditBackend {
  /// kv の値(無ければ null。サーバーにつながっていなければ読めないので null)。
  Future<Map<String, dynamic>?> readKv(String key);

  /// kv を書く(nullなら削除)。つながっていなければ、つながったときに送られる。
  Future<void> writeKv(String key, Map<String, dynamic>? data);

  /// assignments の行を作る/一部を書き換える。つながっていなければ例外。
  Future<void> upsertAssignment(String recordId, Map<String, Object?> data);
}

/// アプリの家のサーバー同期([StudyRepository.homeSync])につなぐ本物。
class HomeChatEditBackend implements ChatEditBackend {
  HomeChatEditBackend(this.repo);

  final StudyRepository repo;

  @override
  Future<Map<String, dynamic>?> readKv(String key) async {
    final api = repo.homeSync.api;
    if (api == null) return null;
    try {
      final row = await api.get('kv', HomeSyncApi.recordId('k:$key'));
      if (row == null || row['deleted'] == true) return null;
      final data = row['data'];
      return data is Map ? data.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeKv(String key, Map<String, dynamic>? data) =>
      repo.homeSync.putKv(key, data);

  @override
  Future<void> upsertAssignment(
      String recordId, Map<String, Object?> data) async {
    final api = repo.homeSync.api;
    if (api == null) throw StateError('自宅サーバーにつながっていません');
    await api.upsert('assignments', recordId, {
      ...data,
      'device': repo.homeSync.device,
      'edited': DateTime.now().millisecondsSinceEpoch,
    });
  }
}

/// 入試(共通テスト・阪大外国語)と学校の小テストに効く形で作らせるための、AIへの指示。
const chatMaterialRules = '入試(共通テスト・阪大外国語)と学校の小テストに効く形で作る。'
    '答えは教材(ノート)に書いてあることだけにし、書かれていないことは足さない。';
