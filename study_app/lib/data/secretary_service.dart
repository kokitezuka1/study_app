import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_boxes.dart';
import 'home_sync_api.dart';
import 'home_sync_engine.dart';

/// 秘書との会話の1通。
@immutable
class SecretaryMessage {
  const SecretaryMessage({
    required this.id,
    required this.at,
    required this.from,
    required this.text,
    this.device = '',
    this.replyTo = '',
    this.via = '',
  });

  final String id;
  final DateTime at;

  /// `user` / `voice` / `secretary` / `claude-code`。
  final String from;
  final String text;
  final String device;

  /// 返事のとき、相手の id。
  final String replyTo;
  final String via;

  bool get isUser => from == 'user' || from == 'voice';

  /// 声で話しかけた発言か(本人の発言として右側に出し、「音声」の印を付ける)。
  bool get isVoice => from == 'voice' || via == 'voice';

  static const _froms = {'user', 'voice', 'secretary', 'claude-code'};

  /// 形が壊れているものは null(会話には出さない)。
  static SecretaryMessage? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final text = raw['text'];
    final from = raw['from'];
    final at = _parseAt(raw['at']);
    if (id is! String || id.isEmpty) return null;
    if (text is! String || text.trim().isEmpty) return null;
    if (from is! String || !_froms.contains(from)) return null;
    if (at == null) return null;
    String opt(String k) => raw[k] is String ? raw[k] as String : '';
    return SecretaryMessage(
      id: id,
      at: at,
      from: from,
      text: text,
      device: opt('device'),
      replyTo: opt('replyTo'),
      via: opt('via'),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'at': SecretaryService.jstIso(at),
        'from': from,
        'device': device,
        'text': text,
      };
}

/// 秘書の声かけ(1件)。
@immutable
class SecretaryNote {
  const SecretaryNote({
    required this.id,
    required this.at,
    required this.title,
    this.kind = '',
    this.body = '',
    this.level = 'info',
    this.undoId = '',
  });

  final String id;
  final DateTime at;
  final String kind;
  final String title;
  final String body;

  /// kind=did の声かけについている、「秘書がやったこと」の id(戻せるとき)。
  final String undoId;

  /// info / warn / praise / alert。
  final String level;

  static SecretaryNote? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final at = _parseAt(raw['at']);
    if (id is! String || id.isEmpty || at == null) return null;
    String opt(String k) => raw[k] is String ? (raw[k] as String).trim() : '';
    final title = opt('title');
    final body = opt('body');
    if (title.isEmpty && body.isEmpty) return null;
    final level = opt('level');
    return SecretaryNote(
      id: id,
      at: at,
      kind: opt('kind'),
      title: title,
      body: body,
      undoId: opt('undoId'),
      level: const {'info', 'warn', 'praise', 'alert'}.contains(level)
          ? level
          : 'info',
    );
  }

  /// 戻せる「やったこと」の声かけか。
  bool get canUndo => kind == 'did' && undoId.isNotEmpty;
}

/// 本人の OK が要る承認待ち(1件)。
@immutable
class SecretaryApproval {
  const SecretaryApproval({
    required this.id,
    required this.at,
    required this.title,
    this.kind = '',
    this.detail = '',
    this.status = 'pending',
  });

  final String id;
  final DateTime at;
  final String kind;
  final String title;
  final String detail;
  final String status;

  static SecretaryApproval? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final at = _parseAt(raw['at']);
    if (id is! String || id.isEmpty || at == null) return null;
    String opt(String k) => raw[k] is String ? (raw[k] as String).trim() : '';
    final title = opt('title');
    if (title.isEmpty) return null;
    return SecretaryApproval(
      id: id,
      at: at,
      kind: opt('kind'),
      title: title,
      detail: opt('detail'),
      status: opt('status').isEmpty ? 'pending' : opt('status'),
    );
  }

  /// 「claude.ai から秘書の窓口へのログイン」の承認か。
  bool get isConnectorLogin => kind == 'connector_login';

  /// ログイン承認の確認コード。detail から4桁の数字を取り出す。
  /// 取れなければ detail をそのまま返す(空なら空)。
  String get confirmCode {
    final m = RegExp(r'(?<!\d)\d{4}(?!\d)').firstMatch(detail);
    return m?.group(0) ?? detail.trim();
  }

  /// ログインの承認が有効な時間。過ぎたものは出さない。
  static const loginWindow = Duration(minutes: 5);
}

/// 自分が付けた OK / やめる / 元に戻す(kv `secretary:decisions`)。
@immutable
class SecretaryDecision {
  const SecretaryDecision({
    required this.id,
    required this.at,
    required bool ok,
  }) : value = ok ? 'ok' : 'no';

  /// 「秘書がやったこと」を元に戻す依頼([id] は undo の id)。
  const SecretaryDecision.undo({required this.id, required this.at})
      : value = 'undo';

  final String id;
  final DateTime at;

  /// `ok` / `no` / `undo`。
  final String value;

  bool get ok => value == 'ok';
  bool get isUndo => value == 'undo';

  static SecretaryDecision? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final at = _parseAt(raw['at']);
    final decision = raw['decision'];
    if (id is! String || id.isEmpty || at == null) return null;
    if (decision == 'undo') return SecretaryDecision.undo(id: id, at: at);
    if (decision != 'ok' && decision != 'no') return null;
    return SecretaryDecision(id: id, at: at, ok: decision == 'ok');
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'at': SecretaryService.jstIso(at),
        'decision': value,
      };
}

/// 秘書がやったこと(kv `secretary:undo`。秘書が書く、アプリは読むだけ)。
@immutable
class SecretaryUndoItem {
  const SecretaryUndoItem({
    required this.id,
    required this.at,
    required this.title,
    required this.status,
    this.kind = '',
    this.day = '',
    this.how = '',
    this.note = '',
  });

  final String id;
  final DateTime at;
  final String title;

  /// done(戻せる)/ undone(戻した)/ undo_failed / reverted(自動で戻した)。
  final String status;

  /// calendar_add / calendar_edit / calendar_remove / agenda_rework /
  /// card_add / workboard_tidy / code_fix。
  final String kind;
  final String day;
  final String how;
  final String note;

  bool get canUndo => status == 'done';

  static SecretaryUndoItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final at = _parseAt(raw['at']);
    if (id is! String || id.isEmpty || at == null) return null;
    String opt(String k) => raw[k] is String ? (raw[k] as String).trim() : '';
    final title = opt('title');
    final status = opt('status');
    if (title.isEmpty || status.isEmpty) return null;
    return SecretaryUndoItem(
      id: id,
      at: at,
      title: title,
      status: status,
      kind: opt('kind'),
      day: opt('day'),
      how: opt('how'),
      note: opt('note'),
    );
  }
}

/// 「やったこと」1件の、画面に出す状態。
enum SecretaryUndoState {
  /// 一覧にない(id だけ分かっている)。戻せるものとして扱う。
  unknown,
  available,
  undoing,
  undone,
  failed,
  reverted,
  other,
}

/// 秘書の報告の1節(kv `secretary:report:{日付}` の sections の1つ)。
@immutable
class ReportSection {
  const ReportSection({
    required this.key,
    required this.title,
    required this.level,
    required this.lines,
  });

  final String key;
  final String title;

  /// `ok` / `warn` / `bad`。知らない値はそのまま持つ(色は灰色)。
  final String level;
  final List<String> lines;

  static const _titles = {
    'study': '勉強',
    'did': '秘書がやったことと承認待ち',
    'systems': 'システムの具合',
    'claude': 'Claudeの使い方',
    'tickets': '依頼票',
    'paused': '止めている・後回しにしているもの',
  };

  bool get isBad => level == 'bad';

  /// 1行目(畳んだときに出す要約)。行が無ければ空。
  String get summary => lines.isEmpty ? '' : lines.first;

  /// 中身が何も無い節は null(出さない)。未知の key・欠けた欄があっても落ちない。
  static ReportSection? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['key'] is String ? raw['key'] as String : '';
    var title = raw['title'] is String ? (raw['title'] as String).trim() : '';
    if (title.isEmpty) title = _titles[key] ?? key;
    final rawLines =
        raw['lines'] is Map ? (raw['lines'] as Map)['items'] : raw['lines'];
    final lines = <String>[
      if (rawLines is List)
        for (final l in rawLines)
          if (l != null && '$l'.trim().isNotEmpty) '$l',
    ];
    if (title.isEmpty && lines.isEmpty) return null;
    return ReportSection(
      key: key,
      title: title,
      level: raw['level'] is String ? raw['level'] as String : 'ok',
      lines: lines,
    );
  }
}

/// 秘書の報告(1回分。朝 6:50・夜 21:35)。
@immutable
class SecretaryReport {
  const SecretaryReport({
    required this.date,
    required this.kind,
    required this.at,
    required this.sections,
    this.earlier = const [],
  });

  final String date;

  /// `morning` / `evening` / その他。
  final String kind;
  final DateTime? at;
  final List<ReportSection> sections;

  /// 同じ日の、前の回の報告(朝の報告など)。
  final List<SecretaryReport> earlier;

  /// 「朝」「夜」。知らない種類は空。
  String get kindLabel => switch (kind) {
        'morning' => '朝',
        'evening' => '夜',
        _ => '',
      };

  /// 日本時間の `HH:MM`。時刻が無ければ空。
  String get timeLabel {
    final t = at;
    if (t == null) return '';
    final j = t.toUtc().add(const Duration(hours: 9));
    return '${j.hour.toString().padLeft(2, '0')}:${j.minute.toString().padLeft(2, '0')}';
  }

  /// 「夜の報告・19:27」。
  String get heading {
    final base = kindLabel.isEmpty ? '報告' : '$kindLabelの報告';
    return timeLabel.isEmpty ? base : '$base・$timeLabel';
  }

  List<ReportSection> get badSections => [
        for (final s in sections)
          if (s.isBad) s,
      ];

  /// 形が壊れている・節が1つも無いものは null。`{"items": {...}}` の包みも読める。
  static SecretaryReport? fromJson(Object? raw, {String date = ''}) {
    var doc = raw;
    if (doc is Map && doc['sections'] == null && doc['items'] is Map) {
      doc = doc['items'];
    }
    if (doc is! Map) return null;
    List<Object?> list(Object? v) => v is List
        ? v
        : v is Map && v['items'] is List
            ? v['items'] as List
            : const [];
    final sections = <ReportSection>[
      for (final s in list(doc['sections']))
        if (ReportSection.fromJson(s) case final x?) x,
    ];
    if (sections.isEmpty) return null;
    return SecretaryReport(
      date: doc['date'] is String ? doc['date'] as String : date,
      kind: doc['kind'] is String ? doc['kind'] as String : '',
      at: _parseAt(doc['at']),
      sections: sections,
      earlier: [
        for (final e in list(doc['earlier']))
          if (e is Map)
            if (SecretaryReport.fromJson({...e, 'earlier': null}, date: date)
                case final r?)
              r,
      ],
    );
  }
}

/// 秘書が起きているか(kv `secretary:status`)。
@immutable
class SecretaryStatus {
  const SecretaryStatus({required this.at, this.alive = true});

  final DateTime at;
  final bool alive;

  static SecretaryStatus? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final at = _parseAt(raw['at']);
    if (at == null) return null;
    return SecretaryStatus(at: at, alive: raw['alive'] != false);
  }
}

/// 通知の受け取り先(kv `secretary:ntfy`。サーバーの秘書が書く)。
/// `{"topic": "...", "server": "https://ntfy.sh"}`。
@immutable
class SecretaryNtfy {
  const SecretaryNtfy({required this.topic, required this.server});

  final String topic;

  /// `https://ntfy.sh` のような、ntfy のサーバー。
  final Uri server;

  static final _topicPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  /// 壊れた形(トピックが無い・変な文字・サーバーが http(s) でない)は null。
  static SecretaryNtfy? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final topic = raw['topic'];
    if (topic is! String || !_topicPattern.hasMatch(topic)) return null;
    final s = raw['server'];
    final server = Uri.tryParse(
      s is String && s.trim().isNotEmpty ? s.trim() : 'https://ntfy.sh',
    );
    if (server == null ||
        !(server.scheme == 'https' || server.scheme == 'http') ||
        server.host.isEmpty) {
      return null;
    }
    return SecretaryNtfy(topic: topic, server: server);
  }

  /// ntfy アプリで購読するためのリンク(`ntfy://ntfy.sh/<topic>`)。
  Uri get appUri => Uri(
        scheme: 'ntfy',
        host: server.host,
        port: server.hasPort ? server.port : null,
        path: '/$topic',
      );

  /// 購読先の URL(`https://ntfy.sh/<topic>`)。コピー用。
  String get subscribeUrl => server.replace(path: '/$topic').toString();
}

/// ntfy アプリの App Store のページ。
final Uri ntfyAppStoreUri = Uri.parse(
  'https://apps.apple.com/app/ntfy/id1625396347',
);

/// 外のアプリ・ページを開く(開けたら true)。テストで差し替える。
Future<bool> Function(Uri uri) secretaryLaunch =
    (uri) => launchUrl(uri, mode: LaunchMode.externalApplication);

/// `printnote://secretary`(通知を押したときに秘書の画面を開くリンク)か。
bool isSecretaryLink(Uri uri) =>
    uri.scheme == 'printnote' &&
    (uri.host == 'secretary' ||
        (uri.host.isEmpty && uri.path.replaceAll('/', '') == 'secretary'));

/// ISO文字列、またはエポックのミリ秒・秒。
DateTime? _parseAt(Object? v) {
  if (v is String) return DateTime.tryParse(v);
  if (v is num) {
    final n = v.toInt();
    return DateTime.fromMillisecondsSinceEpoch(n < 100000000000 ? n * 1000 : n);
  }
  return null;
}

/// 送った1通の状態。
enum SecretaryDelivery {
  /// 端末にためていて、まだサーバーに届いていない。
  unsent,

  /// 届いた。秘書が考えている。
  thinking,

  /// 90秒たっても返事がない。
  noReply,

  /// 返事が来た。
  replied,
}

/// 秘書との会話・声かけ・承認待ち(アプリの「秘書」タブ)。
///
/// データの決まりは家のサーバーの SECRETARY-DESIGN.md 12節。書く側ごとに kv を分けてあり、
/// アプリが書くのは `secretary:chat:{日付}:user` と `secretary:decisions` だけ。
/// 秘書側の kv(`:secretary` の会話・声かけ・承認待ち・status)は読むだけで、絶対に書かない。
class SecretaryService extends ChangeNotifier with WidgetsBindingObserver {
  SecretaryService._();

  static final instance = SecretaryService._();

  static const prefix = 'secretary:';

  /// 会話をさかのぼれる日数(今日を含む)。
  static const maxDays = 7;

  /// 返事を待つ時間。これを過ぎたら「返事をしていません」と出す。
  static const replyTimeout = Duration(seconds: 90);

  /// 秘書の status がこれより古いと「止まっています」と出す。
  static const staleAfter = Duration(minutes: 10);

  /// 画面を開いている間、返事を読み直す間隔。
  static const pollInterval = Duration(seconds: 10);

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  // ---- 時刻 ----

  /// 現在時刻(テストで差し替える)。
  DateTime Function() clock = DateTime.now;

  static DateTime _jst(DateTime t) => t.toUtc().add(const Duration(hours: 9));

  static String _two(int v) => v.toString().padLeft(2, '0');

  /// 日本時間の ISO 文字列(`2026-11-09T21:30:00+09:00`)。
  static String jstIso(DateTime t) {
    final j = _jst(t);
    return '${j.year}-${_two(j.month)}-${_two(j.day)}'
        'T${_two(j.hour)}:${_two(j.minute)}:${_two(j.second)}+09:00';
  }

  /// 日本時間の日付(`2026-11-09`)。
  static String jstDate(DateTime t) {
    final j = _jst(t);
    return '${j.year}-${_two(j.month)}-${_two(j.day)}';
  }

  String get today => jstDate(clock());

  /// [daysBack] 日前(0 が今日)の日付。
  String dateBack(int daysBack) =>
      jstDate(clock().subtract(Duration(days: daysBack)));

  // ---- 外とのつながり ----

  HomeSyncEngine? _engine;

  /// kv を1件読む(なければ null)。画面を開くときにサーバーへ向ける。
  Future<Object?> Function(String key)? reader;

  /// 自分の kv を1件書く(送れなければ端末にため、つながったときに送る)。
  /// 書くのは `secretary:chat:*:user` と `secretary:decisions` だけ。
  Future<void> Function(String key, Map<String, dynamic> data)? writer;

  /// まだ送れていない自分の会話があるか。
  bool Function(String key)? hasPending;

  /// サーバーに届かなかったときのメッセージ(読めていれば null)。
  String? lastError;

  bool refreshing = false;

  void attach(HomeSyncEngine engine) {
    if (!engine.enabled || _engine != null) return;
    _engine = engine;
    writer ??= engine.putKv;
    hasPending ??= (key) => engine.hasPendingKv((k) => k == key);
    engine.onKv(prefix, (rest, value, _) async => receive(rest, value));
  }

  /// サーバーへ直接読みに行く口をつなぐ(画面を開くとき)。
  void bindApi(HomeSyncApi? api) {
    _missing.clear();
    if (api == null) {
      reader = null;
      return;
    }
    reader = (key) async {
      final row = await api.get('kv', HomeSyncApi.recordId('k:$key'));
      if (row == null || row['deleted'] == true) return null;
      return row['data'];
    };
  }

  /// ほかのウィンドウで届いたものを読み直す。
  StreamSubscription<void>? _external;
  void watchWindows() {
    _external ??= AppBoxes.watchExternal('settings', (key) {
      if (!key.startsWith(prefix)) return;
      _mem.remove(key.substring(prefix.length));
      notifyListeners();
    });
  }

  @visibleForTesting
  void resetForTest() {
    _mem.clear();
    _missing.clear();
    _engine = null;
    reader = null;
    writer = null;
    hasPending = null;
    lastError = null;
    refreshing = false;
    clock = DateTime.now;
    _watchers = 0;
    _timer?.cancel();
    _timer = null;
    _ticks = 0;
    _seenCache = null;
    _conversationCache = null;
    _notesCache = null;
    _queued = null;
    notifyListeners();
  }

  // ---- 端末に置いた写し ----

  final Map<String, Object?> _mem = {};

  Object? _get(String rest) {
    if (_mem.containsKey(rest)) return _mem[rest];
    final raw = _box?.get('$prefix$rest');
    Object? value;
    if (raw is String) {
      try {
        value = jsonDecode(raw);
      } catch (_) {}
    }
    return _mem[rest] = value;
  }

  void _put(String rest, Object? value) {
    _missing.remove(rest);
    _mem[rest] = value;
    if (value == null) {
      unawaited(_box?.delete('$prefix$rest'));
    } else {
      unawaited(_box?.put('$prefix$rest', jsonEncode(value)));
    }
  }

  // ---- 読み取り ----

  /// kv の値(`{"messages":[...]}` でも、配列そのものでも)から、1通ずつ取り出す。
  static List<SecretaryMessage> parseMessages(Object? doc) {
    final list = doc is Map ? doc['messages'] : doc;
    return [
      if (list is List)
        for (final raw in list)
          if (SecretaryMessage.fromJson(raw) case final m?) m,
    ];
  }

  /// 複数の会話を、時刻順に混ぜて1本にする。同じ id は1通だけ(先に渡したほうを使う)。
  static List<SecretaryMessage> mergeMessages(
    Iterable<Iterable<SecretaryMessage>> lists,
  ) {
    final byId = <String, SecretaryMessage>{};
    for (final list in lists) {
      for (final m in list) {
        byId.putIfAbsent(m.id, () => m);
      }
    }
    return byId.values.toList()
      ..sort((a, b) {
        final c = a.at.compareTo(b.at);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
  }

  static List<Object?> _items(Object? doc, List<String> names) {
    if (doc is List) return doc;
    if (doc is Map) {
      for (final n in names) {
        if (doc[n] is List) return doc[n] as List;
      }
    }
    return const [];
  }

  static List<SecretaryNote> parseNotes(Object? doc) => [
        for (final raw in _items(doc, const ['items', 'notes']))
          if (SecretaryNote.fromJson(raw) case final n?) n,
      ];

  static List<SecretaryApproval> parseApprovals(Object? doc) => [
        for (final raw in _items(doc, const ['items', 'approvals']))
          if (SecretaryApproval.fromJson(raw) case final a?) a,
      ];

  static List<SecretaryDecision> parseDecisions(Object? doc) => [
        for (final raw in _items(doc, const ['items', 'decisions']))
          if (SecretaryDecision.fromJson(raw) case final d?) d,
      ];

  static List<SecretaryUndoItem> parseUndo(Object? doc) => [
        for (final raw in _items(doc, const ['items']))
          if (SecretaryUndoItem.fromJson(raw) case final u?) u,
      ];

  static String chatKey(String date, String side) => 'chat:$date:$side';

  static String reportKey(String date) => 'report:$date';

  /// 秘書の報告。今日の分、無ければ昨日の分。どちらも無い・壊れていれば null。
  SecretaryReport? report() {
    for (var i = 0; i < 2; i++) {
      final date = dateBack(i);
      final r = SecretaryReport.fromJson(_get(reportKey(date)), date: date);
      if (r != null) return r;
    }
    return null;
  }

  /// [daysBack] 日分(今日から前へ。最大7日)の会話。自分の分と秘書の分を時刻順に混ぜる。
  List<SecretaryMessage> conversation({int daysBack = 1}) {
    final n = daysBack.clamp(1, maxDays);
    final docs = <Object?>[
      for (var i = 0; i < n; i++) ...[
        _get(chatKey(dateBack(i), 'user')),
        _get(chatKey(dateBack(i), 'secretary')),
      ],
    ];
    // 元のデータが同じ(_getは書き換わるまで同じものを返す)なら、読み直さず前回の結果を使う。
    final cached = _conversationCache;
    if (cached != null && _sameDocs(cached.$1, docs)) {
      return List.of(cached.$2);
    }
    final merged = mergeMessages([
      for (var i = 0; i < docs.length; i += 2) ...[
        parseMessages(docs[i]),
        parseMessages(docs[i + 1]),
      ],
    ]);
    _conversationCache = (docs, merged);
    return List.of(merged);
  }

  (List<Object?>, List<SecretaryMessage>)? _conversationCache;
  (Object?, List<SecretaryNote>)? _notesCache;

  static bool _sameDocs(List<Object?> a, List<Object?> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  List<SecretaryMessage> _userMessages(String date) =>
      parseMessages(_get(chatKey(date, 'user')));

  /// 今日の声かけ(新しい順)。
  List<SecretaryNote> notesToday() {
    final doc = _get('notes:$today');
    final cached = _notesCache;
    if (cached != null && identical(cached.$1, doc)) {
      return List.of(cached.$2);
    }
    final byId = <String, SecretaryNote>{};
    for (final n in parseNotes(doc)) {
      byId.putIfAbsent(n.id, () => n);
    }
    final notes = byId.values.toList()..sort((a, b) => b.at.compareTo(a.at));
    _notesCache = (doc, notes);
    return List.of(notes);
  }

  List<SecretaryDecision> decisions() {
    final byId = <String, SecretaryDecision>{};
    for (final d in parseDecisions(_get('decisions'))) {
      final old = byId[d.id];
      if (old == null || d.at.isAfter(old.at)) byId[d.id] = d;
    }
    return byId.values.toList();
  }

  /// OK / やめる を付けていない、承認待ち(古い順)。
  List<SecretaryApproval> pendingApprovals() {
    final decided = {
      for (final d in decisions())
        if (!d.isUndo) d.id,
    };
    final now = clock();
    final byId = <String, SecretaryApproval>{};
    for (final a in parseApprovals(_get('approvals'))) {
      if (a.status != 'pending' || decided.contains(a.id)) continue;
      // ログインの承認は5分だけ。過ぎたものは出さない。
      if (a.isConnectorLogin &&
          now.difference(a.at) >= SecretaryApproval.loginWindow) {
        continue;
      }
      byId.putIfAbsent(a.id, () => a);
    }
    // ログインの承認が一番上。あとは古い順。
    return byId.values.toList()
      ..sort((a, b) {
        if (a.isConnectorLogin != b.isConnectorLogin) {
          return a.isConnectorLogin ? -1 : 1;
        }
        return a.at.compareTo(b.at);
      });
  }

  /// 有効なログインの承認待ち(新しい順)。
  List<SecretaryApproval> pendingLogins() => [
        for (final a in pendingApprovals())
          if (a.isConnectorLogin) a,
      ]..sort((a, b) => b.at.compareTo(a.at));

  // ---- 秘書がやったこと・元に戻す ----

  /// 戻す依頼を出してから、結果を待つ時間。これを過ぎても変わらなければ、また押せる。
  static const undoWait = Duration(minutes: 3);

  /// 秘書がやったこと(新しい順)。
  List<SecretaryUndoItem> undoItems() {
    final byId = <String, SecretaryUndoItem>{};
    for (final u in parseUndo(_get('undo'))) {
      byId.putIfAbsent(u.id, () => u);
    }
    return byId.values.toList()..sort((a, b) => b.at.compareTo(a.at));
  }

  SecretaryUndoItem? undoItem(String id) {
    for (final u in undoItems()) {
      if (u.id == id) return u;
    }
    return null;
  }

  bool _undoAsked(String id) {
    final now = clock();
    for (final d in decisions()) {
      if (d.isUndo && d.id == id && now.difference(d.at) < undoWait) {
        return true;
      }
    }
    return false;
  }

  /// 戻す依頼を出して、結果を待っているものがあるか。
  bool get undoWaiting {
    final now = clock();
    for (final d in decisions()) {
      if (d.isUndo && now.difference(d.at) < undoWait) {
        final item = undoItem(d.id);
        if (item == null || item.canUndo) return true;
      }
    }
    return false;
  }

  SecretaryUndoState undoState(String id) {
    final item = undoItem(id);
    if (item == null) {
      return _undoAsked(id)
          ? SecretaryUndoState.undoing
          : SecretaryUndoState.unknown;
    }
    switch (item.status) {
      case 'done':
        return _undoAsked(id)
            ? SecretaryUndoState.undoing
            : SecretaryUndoState.available;
      case 'undone':
        return SecretaryUndoState.undone;
      case 'undo_failed':
        return SecretaryUndoState.failed;
      case 'reverted':
        return SecretaryUndoState.reverted;
      default:
        return SecretaryUndoState.other;
    }
  }

  /// 戻せる(ボタンを出す)状態か。
  bool canUndoId(String id) {
    final s = undoState(id);
    return s == SecretaryUndoState.available || s == SecretaryUndoState.unknown;
  }

  SecretaryStatus? get status => SecretaryStatus.fromJson(_get('status'));

  /// 秘書が止まっているように見えるか(status の時刻が10分以上古い、または alive が false)。
  bool get stalled {
    final s = status;
    if (s == null) return false;
    return !s.alive || clock().difference(s.at) >= staleAfter;
  }

  // ---- 声かけの既読 ----

  Set<String>? _seenCache;

  Set<String> get _seen => _seenCache ??= {
        if (_box?.get('secretaryNotesSeen') case final List l)
          for (final e in l) '$e',
      };

  /// 見ていない今日の声かけ。
  List<SecretaryNote> get unreadNotes => [
        for (final n in notesToday())
          if (!_seen.contains(n.id)) n,
      ];

  /// タブの印に出す数: 見ていない声かけ + 承認待ち。
  int get badgeCount => unreadNotes.length + pendingApprovals().length;

  /// 今出している声かけを、見たことにする。
  void markNotesSeen() {
    final unread = unreadNotes;
    if (unread.isEmpty) return;
    _seen.addAll(unread.map((n) => n.id));
    final keep = _seen.toList();
    final trimmed = keep.length > 300 ? keep.sublist(keep.length - 300) : keep;
    unawaited(_box?.put('secretaryNotesSeen', trimmed));
    notifyListeners();
  }

  // ---- 送った1通の状態 ----

  /// 送った [m] の状態。
  SecretaryDelivery deliveryOf(
    SecretaryMessage m, {
    required List<SecretaryMessage> all,
  }) {
    final answered = all.any(
      (r) =>
          !r.isUser &&
          (r.replyTo == m.id ||
              (r.replyTo.isEmpty &&
                  r.from == 'secretary' &&
                  r.at.isAfter(m.at))),
    );
    if (answered) return SecretaryDelivery.replied;
    final key = chatKey(jstDate(m.at), 'user');
    final pending = hasPending?.call('$prefix$key') ?? writer == null;
    if (pending) return SecretaryDelivery.unsent;
    return clock().difference(m.at) >= replyTimeout
        ? SecretaryDelivery.noReply
        : SecretaryDelivery.thinking;
  }

  /// [m] が Claude Code とのやり取りか(頼みごと、またはその答え)。
  bool viaClaudeCode(SecretaryMessage m, List<SecretaryMessage> all) {
    if (m.from == 'claude-code' || m.via == 'claude-code') return true;
    if (m.replyTo.isEmpty) return false;
    for (final o in all) {
      if (o.id == m.replyTo) return o.from == 'claude-code';
    }
    return false;
  }

  // ---- 送る・決める ----

  /// 会話を送る。自分の kv(`secretary:chat:{今日}:user`)だけに書く。
  Future<SecretaryMessage?> send(String text, {String device = 'mac'}) async {
    final body = text.trim();
    if (body.isEmpty) return null;
    final now = clock();
    final msg = SecretaryMessage(
      id: '$device-${now.millisecondsSinceEpoch.toRadixString(36)}'
          '${Random().nextInt(1 << 20).toRadixString(36)}',
      at: DateTime.parse(jstIso(now)),
      from: 'user',
      text: body,
      device: device,
    );
    final date = jstDate(now);
    final rest = chatKey(date, 'user');
    final merged = mergeMessages([
      _userMessages(date),
      [msg],
    ]);
    _put(rest, {
      'messages': [for (final m in merged) m.toJson()],
    });
    notifyListeners();
    await _writeUserChat(date);
    return msg;
  }

  /// 他の端末が先に書いたものと混ぜてから、自分の kv に書く。
  Future<void> _writeUserChat(String date) async {
    final rest = chatKey(date, 'user');
    final read = reader;
    if (read != null) {
      try {
        final remote = parseMessages(
          await read('$prefix$rest').timeout(const Duration(seconds: 8)),
        );
        final merged = mergeMessages([_userMessages(date), remote]);
        _put(rest, {
          'messages': [for (final m in merged) m.toJson()],
        });
      } catch (_) {
        // 届かなくても、手元の分を送る列に入れる。
      }
    }
    await _write('$prefix$rest', _get(rest) as Map<String, dynamic>);
    notifyListeners();
  }

  Future<void> _write(String key, Map<String, dynamic> data) async {
    // 秘書側の kv は書かない(自分の kv だけ)。
    assert(key.endsWith(':user') || key == '${prefix}decisions');
    if (!(key.endsWith(':user') || key == '${prefix}decisions')) return;
    try {
      await writer?.call(key, Map<String, dynamic>.from(data));
    } catch (error) {
      lastError = '$error';
    }
  }

  /// 承認待ちに OK / やめる を返す。kv `secretary:decisions` に追記する。
  Future<void> decide(String approvalId, {required bool ok}) =>
      _addDecision(SecretaryDecision(id: approvalId, at: clock(), ok: ok));

  /// 「秘書がやったこと」を元に戻す。kv `secretary:decisions` に追記する
  /// (結果は `secretary:undo` の status と声かけで返る)。
  Future<void> undo(String undoId) async {
    if (!canUndoId(undoId)) return;
    await _addDecision(SecretaryDecision.undo(id: undoId, at: clock()));
    // 結果を早く見るために、すぐ読み直す。
    unawaited(refresh(full: false));
  }

  Future<void> _addDecision(SecretaryDecision d) async {
    _storeDecisions([...decisions(), d]);
    notifyListeners();
    final read = reader;
    if (read != null) {
      try {
        final remote = parseDecisions(
          await read('${prefix}decisions').timeout(const Duration(seconds: 8)),
        );
        _storeDecisions([...remote, ...decisions()]);
      } catch (_) {}
    }
    await _write(
      '${prefix}decisions',
      _get('decisions') as Map<String, dynamic>,
    );
    notifyListeners();
  }

  void _storeDecisions(Iterable<SecretaryDecision> all) {
    final byId = <String, SecretaryDecision>{};
    for (final d in all) {
      final old = byId[d.id];
      if (old == null || d.at.isAfter(old.at)) byId[d.id] = d;
    }
    _put('decisions', {
      'items': [for (final d in byId.values) d.toJson()],
    });
  }

  // ---- 受け取る ----

  /// 同期で届いた kv([rest] は `secretary:` より後ろ)。
  void receive(String rest, Map<String, dynamic>? value) {
    _missing.remove(rest);
    if (rest.startsWith('chat:') && rest.endsWith(':user')) {
      if (value == null) return;
      final date = rest.split(':')[1];
      final mine = _userMessages(date);
      final theirs = parseMessages(value);
      final merged = mergeMessages([mine, theirs]);
      _put(rest, {
        'messages': [for (final m in merged) m.toJson()],
      });
      // 受け取ったほうに足りない自分の分があれば、混ぜたものを書き直す。
      final theirIds = {for (final m in theirs) m.id};
      if (merged.any((m) => !theirIds.contains(m.id))) {
        unawaited(_write('$prefix$rest', _get(rest) as Map<String, dynamic>));
      }
    } else if (rest == 'decisions') {
      _storeDecisions([...decisions(), ...parseDecisions(value)]);
    } else if (rest.startsWith('chat:') ||
        rest.startsWith('notes:') ||
        rest.startsWith('report:') ||
        rest == 'approvals' ||
        rest == 'undo' ||
        rest == 'status') {
      _put(rest, value);
      _prune();
    } else {
      return;
    }
    notifyListeners();
  }

  /// 8日より古い会話・声かけを端末から消す。
  void _prune() {
    final limit = dateBack(maxDays);
    final keys = {
      ..._mem.keys,
      for (final k in _box?.keys ?? const [])
        if ('$k'.startsWith(prefix)) '$k'.substring(prefix.length),
    };
    for (final rest in keys) {
      final parts = rest.split(':');
      if ((parts[0] == 'chat' || parts[0] == 'notes' || parts[0] == 'report') &&
          parts.length > 1 &&
          parts[1].compareTo(limit) < 0) {
        _put(rest, null);
        _mem.remove(rest);
      }
    }
  }

  // ---- サーバーから読み直す ----

  /// 通知の受け取り先(kv `secretary:ntfy`)を読む。無い・壊れている・読めないときは null。
  Future<SecretaryNtfy?> loadNtfy() async {
    try {
      return SecretaryNtfy.fromJson(
        await _read('ntfy').timeout(const Duration(seconds: 8)),
      );
    } catch (_) {
      return null;
    }
  }

  /// サーバーに無かったキー(404)と、調べた時刻。10秒ごとの見張りが、無いキーを
  /// 何度も読みに行かないため(1日に何千回もの 404 になっていた)。
  /// そのキーが同期で届いたとき(receive)・自分で書いたとき(_put)・TTL が切れたときに読み直す。
  final Map<String, DateTime> _missing = {};
  static const missingTtl = Duration(minutes: 10);

  Future<Object?> _read(String rest) async {
    final read = reader;
    if (read == null) return null;
    final at = _missing[rest];
    if (at != null && clock().difference(at) < missingTtl) return null;
    final data = await read('$prefix$rest');
    if (data == null) {
      _missing[rest] = clock();
    } else {
      _missing.remove(rest);
    }
    return data;
  }

  /// サーバーから読み直す。[daysBack] 日分の会話(秘書の分)と、今日の声かけ・承認待ち・状態。
  /// [full] が false のときは、今日の秘書の会話と status だけ(10秒ごとの見張り用)。
  Future<void> refresh({int daysBack = 1, bool full = true}) async {
    if (reader == null) return;
    if (refreshing) {
      // 読んでいる最中の依頼は、終わってからもう一度。
      _queued = (daysBack, full || (_queued?.$2 ?? false));
      return;
    }
    refreshing = true;
    try {
      final n = daysBack.clamp(1, maxDays);
      final keys = <String>[
        for (var i = 0; i < (full ? n : 1); i++)
          chatKey(dateBack(i), 'secretary'),
        'status',
        if (!full && undoWaiting) 'undo',
        if (full) ...[
          for (var i = 0; i < n; i++) chatKey(dateBack(i), 'user'),
          'notes:$today',
          reportKey(today),
          reportKey(dateBack(1)),
          'approvals',
          'decisions',
          'undo',
        ],
      ];
      Object? failure;
      for (final rest in keys) {
        try {
          final data = await _read(rest);
          if (data == null) continue;
          final value = data is Map
              ? Map<String, dynamic>.from(data)
              : <String, dynamic>{'items': data};
          receive(rest, value);
        } catch (error) {
          failure = error;
        }
      }
      lastError = failure == null ? null : '$failure';
    } finally {
      refreshing = false;
      notifyListeners();
    }
    final queued = _queued;
    _queued = null;
    if (queued != null) await refresh(daysBack: queued.$1, full: queued.$2);
  }

  (int, bool)? _queued;

  // ---- 画面を開いている間の見張り ----

  int _watchers = 0;
  Timer? _timer;
  int _ticks = 0;
  int _watchDays = 1;

  /// 画面を開いたとき。最初に1回読み、あとは10秒ごとに画面の経過時間を進める。
  /// 秘書の返事・声かけは、同期エンジンの受信(`secretary:` の受け口)で届くので、
  /// 同期につながっているときは読み直さない(つながっていないときだけ、30秒に1回読み直す)。
  /// アプリが前面でない間は何もしない。
  void startWatching({int daysBack = 1}) {
    _watchDays = daysBack;
    _watchers++;
    if (_timer != null) return;
    _observe(true);
    unawaited(refresh(daysBack: _watchDays));
    _timer = Timer.periodic(pollInterval, (_) {
      if (!_foreground) return;
      _ticks++;
      // 90秒の判定を進めるため、読み直しのたびに画面も描き直す。
      notifyListeners();
      if (_engine != null) return;
      unawaited(refresh(daysBack: _watchDays, full: _ticks % 3 == 0));
    });
  }

  bool _foreground = true;
  bool _observing = false;

  void _observe(bool on) {
    if (on == _observing) return;
    try {
      if (on) {
        WidgetsBinding.instance.addObserver(this);
      } else {
        WidgetsBinding.instance.removeObserver(this);
      }
      _observing = on;
    } catch (_) {
      // Flutter の土台が無い環境(一部のテスト)では、前面の判定をしない。
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final was = _foreground;
    _foreground = state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    // 前面に戻ったら、1回だけ読み直す(裏にいた間の分は同期で届いているはずだが念のため)。
    if (_foreground && !was && _timer != null && _engine == null) {
      unawaited(refresh(daysBack: _watchDays));
    }
  }

  /// 画面を閉じたとき。見張りを止める。
  void stopWatching() {
    if (_watchers > 0) _watchers--;
    if (_watchers == 0) {
      _timer?.cancel();
      _timer = null;
      _ticks = 0;
      _observe(false);
    }
  }

  void setWatchDays(int days) {
    _watchDays = days;
    unawaited(refresh(daysBack: days));
  }

  bool get watching => _timer != null;
}
