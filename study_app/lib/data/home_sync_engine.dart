import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'home_server.dart';
import 'home_server_secrets.dart';
import 'home_sync_api.dart';
import 'app_boxes.dart';
import 'app_windows.dart';

/// 同期エンジンが端末内のデータを読み書きするための窓口(StudyRepositoryが実装)。
abstract class HomeSyncLocal {
  Iterable<String> localDocumentIds();
  Map<String, dynamic>? localDocumentJson(String id);
  Future<void> putLocalDocumentJson(String id, Map<String, dynamic> json);

  /// ノートの読み込み・統合・書き込みを、ほかの書き込みと並ばないよう一続きで行う。
  /// [merge]は書く直前の最新の内容を受け取り、書く内容を返す(nullなら書かない)。
  Future<void> mergeLocalDocumentJson(
    String id,
    Future<Map<String, dynamic>?> Function(Map<String, dynamic>? current) merge,
  );
  Future<void> removeLocalDocument(String id);
  Set<String> imageKeysOfJson(Map<String, dynamic> json);
  Uint8List? imageBytes(String key);
  Future<void> putLocalGroupQuiz(String id, Map<String, dynamic>? json);
}

/// 他の端末から届いた kv の1行([value] は削除ならnull)。
typedef KvHandler = Future<void> Function(
    String id, Map<String, dynamic>? value, Map<String, dynamic> record);

/// 自宅サーバーとのデバイス間同期。
///
/// - 送信: ノートを保存するたびに(少しまとめて)、変更のあったページ・ノート
///   情報・画像だけを送る。ノート全体を1件にしないので、大きいノートも送れる。
/// - 受信: 数秒ごとに、前回より後に更新された行だけを取り込む。
/// - 同じページを両方の端末で直した場合は、後から直した方を採用する。
/// 受け取ったページの取り込み方。
enum PageMerge { same, keepLocal, union, takeRemote }

class HomeSyncEngine extends ChangeNotifier with WidgetsBindingObserver {
  HomeSyncEngine(this.local);

  final HomeSyncLocal local;

  static const _stateBoxName = 'home_sync_v1';

  /// 受信の間隔。何かが変わった直後(この端末で書いた・ほかの端末から届いた)の
  /// 1分間は短く、それ以外は長くする。4秒ごとに通信し続けると、無線が休めず
  /// 電池を使うため(2026-10-16)。前面に戻った・ノートを開いたときはすぐ受信する。
  static const _pullIntervalBusy = Duration(seconds: 4);
  static const _pullIntervalIdle = Duration(seconds: 30);
  static const _busyWindow = Duration(minutes: 1);
  DateTime _lastSyncActivity = DateTime.fromMillisecondsSinceEpoch(0);

  Duration get _nextPullDelay =>
      DateTime.now().difference(_lastSyncActivity) < _busyWindow
          ? _pullIntervalBusy
          : _pullIntervalIdle;

  void _armPullTimer() {
    _pullTimer?.cancel();
    _pullTimer = Timer(_nextPullDelay, () async {
      if (_active) await pullNow();
      _armPullTimer();
    });
  }

  /// 何かが変わったので、しばらくは短い間隔で受信する。
  void _markSyncActivity() {
    final wasIdle = _nextPullDelay == _pullIntervalIdle;
    _lastSyncActivity = DateTime.now();
    if (wasIdle && _pullTimer != null) _armPullTimer();
  }

  static const _pushDelay = Duration(milliseconds: 1200);

  Box<dynamic>? _state;
  HomeSyncApi? _api;
  String _device = '';

  final Set<String> _pushQueue = {};
  Timer? _pushTimer;
  Timer? _pullTimer;
  bool _pushing = false;
  bool _pulling = false;
  bool _active = true;

  final StreamController<String> _remoteChanges =
      StreamController<String>.broadcast();

  /// 他の端末の変更を取り込んだノートのID。
  Stream<String> get remoteChanges => _remoteChanges.stream;

  /// 最後にサーバーと同期できた時刻と、直近のエラー。
  DateTime? lastSyncAt;
  String? lastError;
  bool get busy => _pushing || _pulling;
  bool get enabled => _api != null;

  /// 同期以外の機能(学習支援の問題など)が、同じ接続を使うため。
  HomeSyncApi? get api => _api;

  /// この端末の名前(書き込んだ端末を残すため)。
  String get device => _device.isEmpty && _mirror
      ? (_state?.get('device') as String? ?? '')
      : _device;

  /// iPadの2つ目以降のウィンドウ。送受信はホストのウィンドウに頼む。
  bool _mirror = false;

  /// kv のキーの頭(例 `recording:`)ごとの受け取り口。
  final Map<String, KvHandler> _kvHandlers = {};

  /// 受信が終わるたびに呼ぶ(送れていないファイルの送り直しなど)。
  final List<Future<void> Function()> _afterPull = [];

  /// [prefix] で始まる kv の行を、他の端末から受け取ったときに [handler] を呼ぶ。
  void onKv(String prefix, KvHandler handler) => _kvHandlers[prefix] = handler;

  void afterPull(Future<void> Function() callback) => _afterPull.add(callback);

  /// 起動時の最初の送受信が終わったら完了する。
  Future<void> ready = Future.value();

  /// 同期を始める(合言葉が組み込まれていなければ何もしない)。
  Future<void> start() async {
    if (homeServerSyncKey.isEmpty || kIsWeb) return;
    final config = HomeServerConfig.load();
    if (config.baseUrl.isEmpty) return;
    _state = await AppBoxes.open(_stateBoxName);
    if (!AppWindows.isHost) {
      _startMirror(config);
      return;
    }
    _registerWindowOps();
    _device = _state!.get('device') as String? ??
        'd${Random.secure().nextInt(1 << 32).toRadixString(36)}';
    await _state!.put('device', _device);
    _api = HomeSyncApi(HomeServerClient(config), homeServerSyncKey);
    WidgetsBinding.instance.addObserver(this);
    ready = _initialSync();
  }

  void _startMirror(HomeServerConfig config) {
    _mirror = true;
    _device = _state!.get('device') as String? ?? '';
    // 問題・予定づくりなど、サーバーへ直接聞く機能はこのウィンドウからも使う。
    _api = HomeSyncApi(HomeServerClient(config), homeServerSyncKey);
    WidgetsBinding.instance.addObserver(this);
    AppBoxes.onOtherChange = _onHostChange;
    // このウィンドウを使っている間も、ホストに受信を続けてもらう。
    _armPullTimer();
  }

  /// ほかのウィンドウからの送受信の依頼を受ける(ホスト)。
  void _registerWindowOps() {
    if (!AppWindows.supported) return;
    AppBoxes.hostOps['sync.push'] = (args) async {
      schedulePush(args['id'] as String);
      return null;
    };
    AppBoxes.hostOps['sync.remove'] = (args) async {
      await removeRemote(args['id'] as String,
          (args['images'] as List? ?? const []).cast<String>());
      return null;
    };
    AppBoxes.hostOps['sync.pull'] = (_) async {
      await pullNow();
      return null;
    };
    AppBoxes.hostOps['sync.now'] = (_) async {
      await syncNow();
      return null;
    };
    AppBoxes.hostOps['sync.kv'] = (args) async {
      final data = args['data'];
      await putKv(args['key'] as String,
          data is Map ? Map<String, dynamic>.from(data) : null);
      return null;
    };
  }

  /// ホストが受け取ったkvを、このウィンドウの受け取り口にも渡す。
  Future<void> _onHostChange(Map<dynamic, dynamic> change) async {
    final key = change['kv'];
    if (key is! String) return;
    final value = change['value'];
    final record = change['record'];
    for (final entry in _kvHandlers.entries) {
      if (!key.startsWith(entry.key)) continue;
      try {
        await entry.value(
          key.substring(entry.key.length),
          value is Map ? Map<String, dynamic>.from(value) : null,
          record is Map ? Map<String, dynamic>.from(record) : {},
        );
      } catch (error) {
        debugPrint('Window kv handler failed for $key: $error');
      }
      break;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (_mirror) {
      if (_active) unawaited(syncNow());
      return;
    }
    if (_active) {
      unawaited(syncNow());
    } else {
      // 裏に回る前に、たまっている変更を送り切る。
      unawaited(_flushPushes());
    }
  }

  Future<void> _initialSync() async {
    await pullNow();
    await _flushPendingKv();
    // この端末のノートで、サーバーより新しいもの・まだ無いものを送る。
    for (final id in local.localDocumentIds()) {
      final json = local.localDocumentJson(id);
      if (json != null && json['sync'] != false) _pushQueue.add(id);
    }
    await _flushPushes();
    _armPullTimer();
  }

  /// 今すぐ送受信する(設定画面の「今すぐ同期」・前面復帰時)。
  Future<void> syncNow() async {
    if (_mirror) {
      await _askHost('sync.now');
      return;
    }
    await _flushPushes();
    await _flushPendingKv();
    await pullNow();
  }

  /// ノートを保存したときに呼ぶ。少し待ってまとめて送る。
  void schedulePush(String documentId) {
    if (_api == null) return;
    if (_mirror) {
      unawaited(_askHost('sync.push', {'id': documentId}));
      return;
    }
    _pushQueue.add(documentId);
    _markSyncActivity();
    _pushTimer?.cancel();
    _pushTimer = Timer(_pushDelay, () => unawaited(_flushPushes()));
  }

  Future<void> _flushPushes() async {
    final api = _api;
    if (api == null || _pushing) return;
    _pushing = true;
    notifyListeners();
    final retryAfterPull = <String>{};
    try {
      while (_pushQueue.isNotEmpty) {
        final id = _pushQueue.first;
        _pushQueue.remove(id);
        try {
          if (await _push(api, id)) retryAfterPull.add(id);
          lastError = null;
        } catch (error) {
          // 送れなかったノートは次の機会にもう一度送る。
          _pushQueue.add(id);
          lastError = '送信できませんでした: $error';
          debugPrint('Home sync push failed: $error');
          break;
        }
      }
      if (_pushQueue.isEmpty) lastSyncAt = DateTime.now();
    } finally {
      _pushing = false;
      notifyListeners();
    }
    if (retryAfterPull.isNotEmpty) {
      // 他の端末の変更を先に受け取り、合わせてから、もう一度送る。
      await pullNow();
      _pushQueue.addAll(retryAfterPull);
      _pushTimer?.cancel();
      _pushTimer =
          Timer(const Duration(seconds: 3), () => unawaited(_flushPushes()));
      return;
    }
    if (_pushQueue.isNotEmpty) {
      _pushTimer?.cancel();
      _pushTimer =
          Timer(const Duration(seconds: 15), () => unawaited(_flushPushes()));
    }
  }

  // ---- 送信 ----

  static Map<String, dynamic> metaOf(Map<String, dynamic> doc) {
    final meta = Map<String, dynamic>.of(doc)
      ..remove('pages')
      ..remove('updated');
    meta['pageIds'] = [
      for (final page in doc['pages'] as List? ?? const [])
        if (page is Map) page['id'],
    ];
    return meta;
  }

  /// 保存済みの指紋が旧形式(SHA-1・40桁)なら、候補の内容の旧形式の指紋と比べ、
  /// 一致した候補の新形式の指紋に置き換えて返す(一致しなければそのまま)。
  /// 形式を変えた直後に、全ページが「変わった」と見えて送り直されないようにするため。
  static Object? normalizeSynced(
      Object? stored, List<(Object data, String hash)> candidates) {
    if (stored is! String || stored.length != 40) return stored;
    for (final (data, hash) in candidates) {
      if (legacyJsonFingerprint(data) == stored) return hash;
    }
    return stored;
  }

  /// 受け取ったページを、手元のページにどう取り込むか。
  /// [syncedHash] は、前回サーバーと合わせたときの内容の指紋。
  @visibleForTesting
  static PageMerge decidePageMerge({
    required String remoteHash,
    required String? localHash,
    required String? syncedHash,
  }) {
    if (localHash == remoteHash) return PageMerge.same;
    if (localHash == null) return PageMerge.takeRemote;
    // 受け取ったのが前回合わせた内容そのまま(自分が送ったものの返りなど)なら、
    // 手元の違いは未送信の直し。新しい情報はないので手元を守る。
    if (syncedHash == remoteHash) return PageMerge.keepLocal;
    // 手元に未送信の直しがあり、受け取った内容も新しい → 両方を合わせる。
    if (localHash != syncedHash) return PageMerge.union;
    return PageMerge.takeRemote;
  }

  /// 2つの端末が同じページを(まだ送り合う前に)直したときの合わせ方。
  /// 手書き・付箋・テキスト・画像・問題の印は、どちらかにあるものを全部残す
  /// (片方を丸ごと捨てて、書いた内容が消えるのを防ぐ)。そのほかの設定は[remote]を使う。
  /// どちらかで消したものは、このときだけ戻ってくることがある。
  @visibleForTesting
  static Map<String, dynamic> unionPages(
      Map<String, dynamic> remote, Map<String, dynamic> local) {
    final merged = Map<String, dynamic>.of(remote);
    for (final key in const [
      'strokes',
      'stickers',
      'textNotes',
      'imageNotes',
      'questions',
    ]) {
      final r = (remote[key] as List?) ?? const [];
      final l = (local[key] as List?) ?? const [];
      final ids = {
        for (final item in r)
          if (item is Map) item['id'],
      };
      final extra = [
        for (final item in l)
          if (item is Map && !ids.contains(item['id'])) item,
      ];
      var list = r;
      if (key == 'textNotes') {
        // 同じ箱の文字が食い違うとき、手元がまだ送っていない直しなら手元を残す。
        // 直した時刻('ed')が両方にあれば新しい方、片方でも無ければ手元を優先する。
        final localById = {
          for (final item in l)
            if (item is Map) item['id']: item,
        };
        Object? pick(Object? item) {
          if (item is! Map) return item;
          final mine = localById[item['id']];
          if (mine is Map &&
              mine['text'] != item['text'] &&
              _editedOf(mine) >= _editedOf(item)) {
            return mine;
          }
          return item;
        }

        list = [for (final item in r) pick(item)];
      }
      if (extra.isEmpty && identical(list, r)) continue;
      merged[key] = [...list, ...extra];
    }
    return merged;
  }

  static int _editedOf(Object? note) =>
      note is Map ? ((note['ed'] as num?)?.toInt() ?? 0) : 0;

  /// ページの並びの合わせ方。[primary]を基準に、[other]にしかないページを
  /// [other]での位置(直前のページの後ろ)に入れる。[keepOther]がfalseのページは入れない。
  /// 両方の端末で同時にページを足しても、どちらも消えないようにする。
  @visibleForTesting
  static List<String> unionPageOrder(List<String> primary, List<String> other,
      {bool Function(String id)? keepOther}) {
    final result = List<String>.of(primary);
    for (var i = 0; i < other.length; i++) {
      final id = other[i];
      if (result.contains(id)) continue;
      if (keepOther != null && !keepOther(id)) continue;
      var at = 0;
      for (var j = i - 1; j >= 0; j--) {
        final k = result.indexOf(other[j]);
        if (k >= 0) {
          at = k + 1;
          break;
        }
      }
      result.insert(at, id);
    }
    return result;
  }

  /// ノート情報の中の、idで区別できる一覧(単語帳・目次・AI問題など)。
  static const _idListKeys = [
    'vocabulary',
    'outline',
    'aiQuizzes',
    'aiWritten',
    'studyGuides',
  ];

  /// 2台が同時にノート情報を直したとき、[base]に無いidの要素を[other]から足す。
  @visibleForTesting
  static Map<String, dynamic> unionMetaLists(
      Map<String, dynamic> base, Map<String, dynamic> other) {
    final merged = Map<String, dynamic>.of(base);
    for (final key in _idListKeys) {
      final b = (base[key] as List?) ?? const [];
      final o = (other[key] as List?) ?? const [];
      final ids = {
        for (final item in b)
          if (item is Map) item['id'],
      };
      final extra = [
        for (final item in o)
          if (item is Map && item['id'] != null && !ids.contains(item['id']))
            item,
      ];
      if (extra.isEmpty) continue;
      merged[key] = [...b, ...extra];
    }
    return merged;
  }

  /// 手元の保存内容[local]を書く直前に、Hive の最新[latest]へ他の端末・ウィンドウが
  /// 足した分([basis]=この画面が最後に読んだ/書いた内容に無かったページ・手書き・文字など)を
  /// 取り込む。手元で消したものは戻さない。変わっていなければ[local]のまま返す。
  static Map<String, dynamic> mergeLatestAdditions(
    Map<String, dynamic> local,
    Map<String, dynamic> latest,
    Map<String, dynamic> basis,
  ) {
    if (latest['updated'] == basis['updated']) return local;
    Map<String, Map<String, dynamic>> byId(Map<String, dynamic> doc) => {
          for (final page in doc['pages'] as List? ?? const [])
            if (page is Map) page['id'] as String: page.cast<String, dynamic>(),
        };
    final latestPages = byId(latest);
    final basisPages = byId(basis);
    final localPages = byId(local);
    final localOrder = localPages.keys.toList();
    final latestOrder = latestPages.keys.toList();
    var changed = false;
    final pages = <String, Map<String, dynamic>>{...localPages};
    // 他の端末で足されたページ(この画面が知らず、手元にも無い)。
    final order = unionPageOrder(localOrder, latestOrder,
        keepOther: (id) => !basisPages.containsKey(id));
    for (final id in order) {
      if (pages.containsKey(id)) continue;
      pages[id] = latestPages[id]!;
      changed = true;
    }
    // 既にあるページに、他で足された手書き・付箋・文字などを足す。
    for (final id in localPages.keys) {
      final theirs = latestPages[id];
      final base = basisPages[id];
      if (theirs == null || base == null) continue;
      final mine = pages[id]!;
      Map<String, dynamic>? updated;
      for (final key in const [
        'strokes',
        'stickers',
        'textNotes',
        'imageNotes',
        'questions',
      ]) {
        final baseIds = {
          for (final item in (base[key] as List?) ?? const [])
            if (item is Map) item['id'],
        };
        final myIds = {
          for (final item in (mine[key] as List?) ?? const [])
            if (item is Map) item['id'],
        };
        final added = [
          for (final item in (theirs[key] as List?) ?? const [])
            if (item is Map &&
                !baseIds.contains(item['id']) &&
                !myIds.contains(item['id']))
              item,
        ];
        if (added.isEmpty) continue;
        updated ??= Map<String, dynamic>.of(mine);
        updated[key] = [...((mine[key] as List?) ?? const []), ...added];
      }
      if (updated != null) {
        pages[id] = updated;
        changed = true;
      }
    }
    if (!changed) return local;
    return Map<String, dynamic>.of(local)
      ..['pages'] = [
        for (final id in order)
          if (pages[id] != null) pages[id],
      ];
  }

  static int _ms(Object? iso) =>
      iso is String ? (DateTime.tryParse(iso)?.millisecondsSinceEpoch ?? 0) : 0;

  /// ノートを送る。サーバーに未受信の変更があって送らなかったページがあれば true。
  Future<bool> _push(HomeSyncApi api, String noteId) async {
    final state = _state!;
    final json = local.localDocumentJson(noteId);
    if (json == null || json['sync'] == false) return false;

    // ページが参照する画像を先に置く(受け取った側で画像が欠けないように)。
    for (final key in local.imageKeysOfJson(json)) {
      if (state.get('blob:$key') == true) continue;
      final bytes = local.imageBytes(key);
      if (bytes == null) continue;
      await api.uploadBlob(key, bytes);
      await state.put('blob:$key', true);
    }

    final edited = _ms(json['updated']);
    var unseenOnServer = false;
    final pageIds = <String>[];
    for (final page in json['pages'] as List? ?? const []) {
      if (page is! Map) continue;
      final pageId = page['id'] as String;
      pageIds.add(pageId);
      final hash = jsonFingerprint(page);
      final storedPage =
          normalizeSynced(state.get('page:$pageId'), [(page, hash)]);
      if (storedPage == hash) {
        if (state.get('page:$pageId') != hash) {
          await state.put('page:$pageId', hash);
        }
        continue;
      }
      // サーバーに、まだ受け取っていない他の端末の変更があるなら、上書きしない。
      // 先に受信して合わせてから送る(古い内容で、他の端末の書き込みを消さないため)。
      final onServer =
          await api.get('pages', HomeSyncApi.recordId('p:$pageId'));
      final serverData = onServer?['data'];
      if (onServer != null &&
          onServer['deleted'] != true &&
          serverData is Map) {
        final serverHash = jsonFingerprint(serverData);
        final storedForServer = normalizeSynced(state.get('page:$pageId'),
            [(serverData, serverHash), (page, hash)]);
        if (serverHash != hash && serverHash != storedForServer) {
          unseenOnServer = true;
          continue;
        }
      }
      await api.upsert('pages', HomeSyncApi.recordId('p:$pageId'), {
        'note_id': noteId,
        'page_id': pageId,
        'data': page,
        'edited': edited,
        'deleted': false,
        'device': _device,
      });
      await state.put('page:$pageId', hash);
    }
    final previous =
        (state.get('pages:$noteId') as List?)?.cast<String>() ?? const [];
    for (final removed in previous.where((id) => !pageIds.contains(id))) {
      await api.upsert('pages', HomeSyncApi.recordId('p:$removed'), {
        'note_id': noteId,
        'page_id': removed,
        'data': <String, dynamic>{},
        'edited': edited,
        'deleted': true,
        'device': _device,
      });
      await state.delete('page:$removed');
    }
    await state.put('pages:$noteId', pageIds);

    final meta = metaOf(json);
    final metaHash = jsonFingerprint(meta);
    if (normalizeSynced(state.get('meta:$noteId'), [(meta, metaHash)]) !=
        metaHash) {
      await api.upsert('notes', HomeSyncApi.recordId('n:$noteId'), {
        'note_id': noteId,
        'meta': meta,
        'edited': edited,
        'deleted': false,
        'device': _device,
      });
      await state.put('meta:$noteId', metaHash);
    }
    return unseenOnServer;
  }

  /// ノートを消したとき、または同期をオフにしたとき。他の端末からも消える。
  Future<void> removeRemote(String noteId, Iterable<String> imageKeys) async {
    final api = _api;
    if (api == null) return;
    if (_mirror) {
      await _askHost(
          'sync.remove', {'id': noteId, 'images': imageKeys.toList()});
      return;
    }
    _pushQueue.remove(noteId);
    final state = _state!;
    try {
      await api.upsert('notes', HomeSyncApi.recordId('n:$noteId'), {
        'note_id': noteId,
        'meta': <String, dynamic>{},
        'edited': DateTime.now().millisecondsSinceEpoch,
        'deleted': true,
        'device': _device,
      });
      final pages =
          (state.get('pages:$noteId') as List?)?.cast<String>() ?? const [];
      for (final pageId in pages) {
        await api.delete('pages', HomeSyncApi.recordId('p:$pageId'));
        await state.delete('page:$pageId');
      }
      for (final key in imageKeys) {
        await api.deleteBlob(key);
        await state.delete('blob:$key');
      }
      await state.delete('pages:$noteId');
      await state.delete('meta:$noteId');
    } catch (error) {
      lastError = '削除を送れませんでした: $error';
      notifyListeners();
    }
  }

  // ---- 受信 ----

  Future<void> pullNow() async {
    final api = _api;
    if (api == null || _pulling) return;
    if (_mirror) {
      await _askHost('sync.pull');
      return;
    }
    _pulling = true;
    final state = _state!;
    final hadError = lastError != null;
    var changed = false;
    try {
      final notes = await api.listSince(
          'notes', state.get('cursor:notes') as String? ?? '');
      final pages = await api.listSince(
          'pages', state.get('cursor:pages') as String? ?? '');
      final kvs =
          await api.listSince('kv', state.get('cursor:kv') as String? ?? '');

      final metaByNote = {
        for (final record in notes) record['note_id'] as String: record,
      };
      final pagesByNote = <String, List<Map<String, dynamic>>>{};
      for (final record in pages) {
        (pagesByNote[record['note_id'] as String] ??= []).add(record);
      }
      for (final noteId in {...metaByNote.keys, ...pagesByNote.keys}) {
        await _applyRemote(
            api, noteId, metaByNote[noteId], pagesByNote[noteId] ?? const []);
      }
      for (final record in kvs) {
        final key = record['key'] as String? ?? '';
        final data = record['data'];
        // 配列で書かれたもの(秘書の声かけ・承認待ち)は {"items": [...]} にして渡す。
        final value =
            record['deleted'] == true || (data is! Map && data is! List)
                ? null
                : data is List
                    ? <String, dynamic>{'items': data}
                    : (data as Map).cast<String, dynamic>();
        if (key.startsWith('groupQuiz:')) {
          await local.putLocalGroupQuiz(
              key.substring('groupQuiz:'.length), value);
          continue;
        }
        for (final entry in _kvHandlers.entries) {
          if (!key.startsWith(entry.key)) continue;
          // この端末が送ったものは、もう手元にある。
          if (record['device'] == _device) break;
          try {
            await entry.value(key.substring(entry.key.length), value, record);
            AppWindows.broadcast({'kv': key, 'value': value, 'record': record});
          } catch (error) {
            debugPrint('Home sync kv handler failed for $key: $error');
          }
          break;
        }
      }

      Future<void> advance(
          String name, List<Map<String, dynamic>> items) async {
        if (items.isEmpty) return;
        await state.put('cursor:$name', items.last['updated'] as String);
      }

      await advance('notes', notes);
      await advance('pages', pages);
      await advance('kv', kvs);
      changed = notes.isNotEmpty || pages.isNotEmpty || kvs.isNotEmpty;
      if (changed) _markSyncActivity();
      lastSyncAt = DateTime.now();
      lastError = null;
      if (state.keys.any((k) => '$k'.startsWith('pendingKv:'))) {
        unawaited(_flushPendingKv());
      }
      for (final callback in _afterPull) {
        unawaited(callback().catchError((Object error) {
          debugPrint('Home sync after-pull task failed: $error');
        }));
      }
    } catch (error) {
      lastError = '受信できませんでした: $error';
      debugPrint('Home sync pull failed: $error');
    } finally {
      _pulling = false;
      // 何も届かなかった受信では画面を作り直さない(数秒ごとの再描画を避ける)。
      if (changed || hadError != (lastError != null)) notifyListeners();
    }
  }

  Future<void> _applyRemote(
    HomeSyncApi api,
    String noteId,
    Map<String, dynamic>? metaRecord,
    List<Map<String, dynamic>> pageRecords,
  ) async {
    final state = _state!;
    final localJson = local.localDocumentJson(noteId);
    if (metaRecord?['deleted'] == true) {
      if (localJson != null && localJson['sync'] != false) {
        await local.removeLocalDocument(noteId);
        _remoteChanges.add(noteId);
      }
      await state.delete('meta:$noteId');
      await state.delete('pages:$noteId');
      return;
    }
    if (localJson != null && localJson['sync'] == false) return;

    if (metaRecord == null && localJson == null) {
      // ページだけ届いた知らないノートは、ノート情報も取ってくる。
      metaRecord = await api.get('notes', HomeSyncApi.recordId('n:$noteId'));
      if (metaRecord == null || metaRecord['deleted'] == true) return;
    }

    // 通信が要る分(手元に無いページの取得)は、書き込みの順番待ちに入る前に済ませる。
    final prefetched = <String, Map<String, dynamic>>{};
    if (metaRecord != null) {
      final meta =
          (metaRecord['meta'] as Map? ?? const {}).cast<String, dynamic>();
      final haveLocal = {
        for (final page in localJson?['pages'] as List? ?? const [])
          if (page is Map) page['id'],
        for (final record in pageRecords) record['page_id'],
      };
      for (final id in (meta['pageIds'] as List? ?? const []).cast<String>()) {
        if (haveLocal.contains(id)) continue;
        final record = await api.get('pages', HomeSyncApi.recordId('p:$id'));
        final data = record?['data'];
        if (record == null || record['deleted'] == true || data is! Map) {
          continue;
        }
        prefetched[id] = record;
      }
    }

    // 読み込み・統合・書き込みを一続きにする(その間に自分が保存した分を、古い内容で消さない)。
    var wrote = false;
    var mergedLocalEdits = false;
    await local.mergeLocalDocumentJson(noteId, (fresh) async {
      final result = await _mergeRemote(
        state,
        noteId,
        fresh,
        metaRecord,
        pageRecords,
        prefetched,
      );
      if (result == null) return null;
      wrote = true;
      mergedLocalEdits = result.mergedLocalEdits;
      return result.json;
    });
    if (!wrote) return;
    _remoteChanges.add(noteId);
    // 合わせた内容(この端末の未送信分を含む)をほかの端末へ送る。
    if (mergedLocalEdits) schedulePush(noteId);
  }

  /// 受け取った内容を、手元の最新の内容[localJson]に統合する。書くべき内容を返す(変化なしならnull)。
  Future<({Map<String, dynamic> json, bool mergedLocalEdits})?> _mergeRemote(
    Box<dynamic> state,
    String noteId,
    Map<String, dynamic>? localJson,
    Map<String, dynamic>? metaRecord,
    List<Map<String, dynamic>> pageRecords,
    Map<String, Map<String, dynamic>> prefetched,
  ) async {
    if (localJson != null && localJson['sync'] == false) return null;
    if (metaRecord == null && localJson == null) return null;
    final localUpdated = _ms(localJson?['updated']);
    final pages = <String, Map<String, dynamic>>{
      for (final page in localJson?['pages'] as List? ?? const [])
        if (page is Map) page['id'] as String: page.cast<String, dynamic>(),
    };
    final localOrder = pages.keys.toList();
    var changed = false;
    var mergedLocalEdits = false;
    var remoteEdited = 0;

    for (final record in pageRecords) {
      final pageId = record['page_id'] as String;
      final edited = (record['edited'] as num?)?.toInt() ?? 0;
      remoteEdited = max(remoteEdited, edited);
      if (record['deleted'] == true) {
        if (pages.remove(pageId) != null) changed = true;
        await state.delete('page:$pageId');
        continue;
      }
      final data = record['data'];
      if (data is! Map) continue;
      final remoteHash = jsonFingerprint(data);
      final localPage = pages[pageId];
      final localHash = localPage == null ? null : jsonFingerprint(localPage);
      if (localHash == remoteHash) {
        await state.put('page:$pageId', remoteHash);
        continue;
      }
      final stateHash = normalizeSynced(state.get('page:$pageId'), [
        (data, remoteHash),
        if (localPage != null) (localPage, localHash!),
      ]);
      final decision = decidePageMerge(
        remoteHash: remoteHash,
        localHash: localHash,
        syncedHash: stateHash is String ? stateHash : null,
      );
      // 受け取った内容が、この端末が前回送った(受け取った)ものと同じなら新しい情報はない。
      // 手元の直し(消した線など)を、古い内容で戻さない。
      if (decision == PageMerge.keepLocal) continue;
      if (decision == PageMerge.union) {
        // この端末でも直していた(まだ送っていない)なら、片方を捨てずに両方の内容を合わせる。
        // 合わせた結果は、あとで送る(state は受け取った内容にしておくので、手元が「未送信」になる)。
        pages[pageId] = unionPages(data.cast<String, dynamic>(), localPage!);
        mergedLocalEdits = true;
      } else {
        pages[pageId] = data.cast<String, dynamic>();
      }
      await state.put('page:$pageId', remoteHash);
      changed = true;
    }

    Map<String, dynamic> base;
    List<String> order;
    if (metaRecord != null) {
      final meta =
          (metaRecord['meta'] as Map? ?? const {}).cast<String, dynamic>();
      final edited = (metaRecord['edited'] as num?)?.toInt() ?? 0;
      remoteEdited = max(remoteEdited, edited);
      final metaHash = jsonFingerprint(meta);
      final localMeta = localJson == null ? null : metaOf(localJson);
      final localMetaHash =
          localMeta == null ? null : jsonFingerprint(localMeta);
      final localMetaUnsent = localMeta != null &&
          localMetaHash !=
              normalizeSynced(state.get('meta:$noteId'), [
                (meta, metaHash),
                (localMeta, localMetaHash!),
              ]);
      final useRemote =
          localMeta == null || !localMetaUnsent || edited >= localUpdated;
      final remoteIds = (meta['pageIds'] as List? ?? const []).cast<String>();
      final syncedIds = (state.get('pages:$noteId') as List?)?.cast<String>() ??
          const <String>[];
      if (useRemote) {
        if (localMetaHash != metaHash) changed = true;
        await state.put('meta:$noteId', metaHash);
        base = Map<String, dynamic>.of(meta);
        order = remoteIds;
        // サーバーにまだ無い、この端末で足したページは残す。
        order = unionPageOrder(order, localOrder,
            keepOther: (id) => state.get('page:$id') == null);
      } else {
        base = Map<String, dynamic>.of(localMeta);
        order = (base['pageIds'] as List? ?? const []).cast<String>();
        // 手元の方が新しくても、他の端末が足したページ(前回合わせたときに無かったもの)は残す。
        order = unionPageOrder(order, remoteIds,
            keepOther: (id) => !syncedIds.contains(id));
      }
      base.remove('pageIds');
      if (localMeta != null && localMetaUnsent && localMetaHash != metaHash) {
        // 両方で直したときは、単語帳・目次などのidのある一覧を和集合にする。
        final unioned = useRemote
            ? unionMetaLists(base, localMeta)
            : unionMetaLists(base, meta);
        if (jsonFingerprint(unioned) != jsonFingerprint(base)) {
          base = unioned;
          mergedLocalEdits = true;
          changed = true;
        }
      }
      for (final id in order) {
        if (pages.containsKey(id)) continue;
        final record = prefetched[id];
        final data = record?['data'];
        if (record == null || data is! Map) continue;
        pages[id] = data.cast<String, dynamic>();
        await state.put('page:$id', jsonFingerprint(data));
        changed = true;
      }
    } else {
      base = Map<String, dynamic>.of(localJson!)..remove('pages');
      order = localOrder;
    }
    if (!changed) return null;

    final merged = base
      ..['pages'] = [
        for (final id in order)
          if (pages[id] != null) pages[id],
      ]
      // 手元の保存時刻と同じにならないよう、取り込みのたびに進める(保存側が「他で変わった」と気づける)。
      ..['updated'] = DateTime.fromMillisecondsSinceEpoch(
              max(localUpdated + (localJson == null ? 0 : 1), remoteEdited))
          .toIso8601String();
    if (merged['id'] == null || merged['title'] == null) return null;
    await state.put('pages:$noteId', order.where(pages.containsKey).toList());
    return (json: merged, mergedLocalEdits: mergedLocalEdits);
  }

  // ---- グループ問題などの小さなデータ ----

  /// 小さなデータを1件送る(nullなら削除)。送れなければ、つながったときに送り直す。
  Future<void> putKv(String key, Map<String, dynamic>? data) async {
    final state = _state;
    if (_api == null || state == null) return;
    if (_mirror) {
      await _askHost('sync.kv', {'key': key, 'data': data});
      return;
    }
    await state.put('pendingKv:$key', {
      'data': data,
      'edited': DateTime.now().millisecondsSinceEpoch,
    });
    await _flushPendingKv();
  }

  bool _flushingKv = false;

  /// まだ送れていない小さなデータ([test]に合うキー)があるか。
  bool hasPendingKv(bool Function(String key) test) =>
      _state?.keys.any((k) {
        final s = '$k';
        return s.startsWith('pendingKv:') &&
            test(s.substring('pendingKv:'.length));
      }) ??
      false;

  Future<void> _flushPendingKv() async {
    final api = _api;
    final state = _state;
    if (api == null || state == null || _flushingKv) return;
    _flushingKv = true;
    try {
      final keys = [
        for (final k in state.keys)
          if ('$k'.startsWith('pendingKv:')) '$k',
      ];
      for (final stateKey in keys) {
        final pending = state.get(stateKey);
        final key = stateKey.substring('pendingKv:'.length);
        if (pending is! Map) {
          await state.delete(stateKey);
          continue;
        }
        final data = pending['data'];
        await api.upsert('kv', HomeSyncApi.recordId('k:$key'), {
          'key': key,
          'data': data is Map ? data : <String, dynamic>{},
          'edited': pending['edited'] ?? DateTime.now().millisecondsSinceEpoch,
          'deleted': data == null,
          'device': _device,
        });
        // 送っている間に新しい値が入っていなければ、送り終わり。
        if (identical(state.get(stateKey), pending) ||
            jsonFingerprint(state.get(stateKey)) == jsonFingerprint(pending)) {
          await state.delete(stateKey);
        }
      }
    } catch (error) {
      lastError = '送信できませんでした: $error';
      notifyListeners();
    } finally {
      _flushingKv = false;
    }
  }

  // ---- 大きなファイル(録音など) ----

  /// ファイルを置く。置けたらtrue(すでにあってもtrue)。
  Future<bool> putBlob(String key, Uint8List bytes) async {
    final api = _api;
    if (api == null) return false;
    try {
      await api.uploadBlob(key, bytes);
      return true;
    } catch (error) {
      debugPrint('Home sync blob upload failed: $error');
      return false;
    }
  }

  Future<void> removeBlob(String key) async {
    try {
      await _api?.deleteBlob(key);
    } catch (error) {
      debugPrint('Home sync blob delete failed: $error');
    }
  }

  // ---- 画像 ----

  Future<Uint8List?> downloadImage(String key) async {
    final api = _api;
    if (api == null) return null;
    try {
      final bytes = await api.downloadBlob(key);
      if (bytes != null) await _state?.put('blob:$key', true);
      return bytes;
    } catch (error) {
      debugPrint('Home sync image download failed: $error');
      return null;
    }
  }

  /// Firebaseから移してきた画像などを、自宅サーバーにも置く。
  Future<void> uploadImage(String key, Uint8List bytes) async {
    final api = _api;
    if (api == null || _state?.get('blob:$key') == true) return;
    try {
      await api.uploadBlob(key, bytes);
      await _state?.put('blob:$key', true);
    } catch (error) {
      debugPrint('Home sync image upload failed: $error');
    }
  }

  Future<void> _askHost(String op, [Map<String, Object?>? args]) async {
    try {
      await AppBoxes.askHost(op, args);
    } catch (error) {
      debugPrint('Window sync request failed ($op): $error');
    }
  }

  @override
  void dispose() {
    _pushTimer?.cancel();
    _pullTimer?.cancel();
    _remoteChanges.close();
    if (_api != null) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
