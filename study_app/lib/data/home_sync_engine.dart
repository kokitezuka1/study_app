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
import 'doc_crdt.dart';
import 'hlc.dart';
import 'power_saver.dart';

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
/// - 混ぜ方は [DocCrdt]: 部品(線・文字・画像…)ごとの版と、消した印(墓石)で決める。
///   どの順で混ぜても同じ結果になるので、2台が同時に直しても書いたものは消えず、
///   消したものも戻らない。詳しくは docs/sync-crdt-spec.md。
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

  /// 低電力モードで電源につながっていないときの間隔(通信の回数を減らす)。
  /// 電源につながる・低電力モードが切れたら、次の予約から元の間隔に戻る。
  static const _pullIntervalBusySaving = Duration(seconds: 15);
  static const _pullIntervalIdleSaving = Duration(seconds: 120);

  bool get _isBusy =>
      DateTime.now().difference(_lastSyncActivity) < _busyWindow;

  Duration get _nextPullDelay {
    if (PowerSaver.instance.saving) {
      return _isBusy ? _pullIntervalBusySaving : _pullIntervalIdleSaving;
    }
    return _isBusy ? _pullIntervalBusy : _pullIntervalIdle;
  }

  void _armPullTimer() {
    _pullTimer?.cancel();
    _pullTimer = Timer(_nextPullDelay, () async {
      if (_active) await pullNow();
      _armPullTimer();
    });
  }

  /// 何かが変わったので、しばらくは短い間隔で受信する。
  void _markSyncActivity() {
    final wasIdle = !_isBusy;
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

  /// この端末で、画面の外から([noteId] のノートを)書き換えたことを、開いているノートに知らせる
  /// (秘書の操作など。他の端末の変更を取り込んだときと同じ流れで、画面が追いつく)。
  void announceNoteChanged(String noteId) => _remoteChanges.add(noteId);

  /// 最後にサーバーと同期できた時刻と、直近のエラー。
  /// 送信・受信・削除のエラーは別々に持つ(送信のエラーを、あとの受信の成功で消さない)。
  DateTime? lastSyncAt;
  String? _pushError;
  String? _pullError;
  String? _otherError;
  String? get lastError => _pushError ?? _pullError ?? _otherError;

  /// ノートごとの送信エラー(送れたら消える)。
  final Map<String, String> _noteErrors = {};
  Map<String, String> get pushErrors => Map.unmodifiable(_noteErrors);

  /// まだ送れていない変更があるノートの数。
  int get pendingPushCount => _pushQueue.length;

  /// ノートの変更が、まだ届いていないとき、いつからか。
  final Map<String, DateTime> _unsentSince = {};

  /// [noteId] の変更が[olderThan]より長く送れていないか(図書館のカードに印を出す用)。
  bool hasLongUnsent(String noteId,
          {Duration olderThan = const Duration(minutes: 2)}) =>
      _unsentSince[noteId] != null &&
      DateTime.now().difference(_unsentSince[noteId]!) > olderThan;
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
  void onKv(String prefix, KvHandler handler) {
    _kvHandlers[prefix] = handler;
    // 受け口が付く前に届いていた分(起動直後の最初の受信など)を、ここで渡す。
    for (final key in _unhandledKv.keys.toList()) {
      if (_handlerFor(key)?.key != prefix) continue;
      final (value, record) = _unhandledKv.remove(key)!;
      unawaited(_deliverKv(key, value, record, handler, prefix));
    }
  }

  /// 受け口がまだ無かった kv の行(キー → 値・行)。受信の位置は進むので、捨てずに取っておく。
  final Map<String, (Map<String, dynamic>?, Map<String, dynamic>)> _unhandledKv =
      {};

  Future<void> _deliverKv(String key, Map<String, dynamic>? value,
      Map<String, dynamic> record, KvHandler handler, String prefix) async {
    // この端末が送ったものは、もう手元にある。
    if (record['device'] == _device) return;
    try {
      await handler(key.substring(prefix.length), value, record);
      AppWindows.broadcast({'kv': key, 'value': value, 'record': record});
    } catch (error) {
      debugPrint('Home sync kv handler failed for $key: $error');
    }
  }

  /// サーバー側の処理(秘書・予定づくりなど)が書いた kv の `device`。
  /// 30秒ごとの status などで、受信の頻度を上げ続けないために、活動の数に入れない。
  static const _serverDevices = {'server', 'secretary', 'remote'};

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
    _startClock(_device);
    _api = HomeSyncApi(HomeServerClient(config), homeServerSyncKey);
    WidgetsBinding.instance.addObserver(this);
    ready = _initialSync();
  }

  /// 接続設定(URL・合言葉)を保存し直したあと、再起動せずに新しい設定で同期をつなぎ直す。
  /// まだ始めていなければ [start] する。つなぎ直したあとはすぐ送受信する。
  Future<void> reconfigure() async {
    if (homeServerSyncKey.isEmpty || kIsWeb) return;
    final config = HomeServerConfig.load();
    if (_state == null) {
      await start();
      return;
    }
    applyConfig(config, homeServerSyncKey);
    if (_api != null) unawaited(syncNow().catchError((_) {}));
  }

  /// 新しい設定で [api] を作り直す(URLが空なら同期を止める)。直前の通信エラーの表示も消す。
  @visibleForTesting
  void applyConfig(HomeServerConfig config, String syncKey) {
    _api = config.baseUrl.isEmpty
        ? null
        : HomeSyncApi(HomeServerClient(config), syncKey);
    _pushError = _pullError = _otherError = null;
    notifyListeners();
  }

  /// テスト用: サーバー・状態の保存先・端末idを直接つなぐ(合言葉や設定なしで動かす)。
  @visibleForTesting
  void debugAttach(HomeSyncApi api, Box<dynamic> state, String device) {
    _state = state;
    _device = device;
    _api = api;
  }

  Timer? _clockSave;

  /// 版の時計に端末idを与え、前回の値から続ける(再起動しても逆戻りしない)。
  void _startClock(String device) {
    final clock = Hlc.shared;
    clock.device = device;
    clock.restore(_state!.get('hlc') as String?);
    clock.onAdvance = (value) {
      _clockSave ??= Timer(const Duration(seconds: 1), () {
        _clockSave = null;
        unawaited(_state?.put('hlc', Hlc.shared.current) ?? Future.value());
      });
    };
  }

  void _startMirror(HomeServerConfig config) {
    _mirror = true;
    _device = _state!.get('device') as String? ?? '';
    // ホストと同じ版を同時に作らないよう、端末idを分ける。
    Hlc.shared.device = '${_device}w';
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
    final entry = _handlerFor(key);
    if (entry == null) return;
    try {
      await entry.value(
        key.substring(entry.key.length),
        value is Map ? Map<String, dynamic>.from(value) : null,
        record is Map ? Map<String, dynamic>.from(record) : {},
      );
    } catch (error) {
      debugPrint('Window kv handler failed for $key: $error');
    }
  }

  /// [key] に合う受け口。頭が重なるとき(`secretary:` と `secretary:appcmd:`)は、長いほうを使う。
  MapEntry<String, KvHandler>? _handlerFor(String key) {
    MapEntry<String, KvHandler>? best;
    for (final entry in _kvHandlers.entries) {
      if (!key.startsWith(entry.key)) continue;
      if (best == null || entry.key.length > best.key.length) best = entry;
    }
    return best;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // macOS はウィンドウが前面でないだけで inactive になる。受信は止めない
    // (止めるのは、画面が隠れた・裏に回ったとき)。
    final wasActive = _active;
    _active = state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (_mirror) {
      if (_active && !wasActive) unawaited(syncNow());
      return;
    }
    if (state == AppLifecycleState.resumed) {
      unawaited(syncNow());
    } else if (!_active) {
      // 裏に回る前に、たまっている変更を送り切る。
      unawaited(_flushPushes());
    }
  }

  Future<void> _initialSync() async {
    await pullNow();
    await _flushPendingKv();
    await _retryPendingDeletes();
    // 前回送り切れなかった(裏に回って中断した)ノートを、まず送る。
    final saved = _state?.get('pushQueue');
    if (saved is List) _pushQueue.addAll(saved.whereType<String>());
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
    _unsentSince.putIfAbsent(documentId, DateTime.now);
    _persistQueue();
    _markSyncActivity();
    _pushTimer?.cancel();
    _pushTimer = Timer(_pushDelay, () => unawaited(_flushPushes()));
  }

  /// 送り待ちを保存する(送信の途中で裏に回されても、次の起動で続きを送れるように)。
  void _persistQueue() {
    final state = _state;
    if (state == null) return;
    unawaited(state.put('pushQueue', _pushQueue.toList()));
  }

  /// ノートを開いたとき。すぐ受信して、他の端末の最新の内容を取り込む。
  /// 直前に受信していれば待たない。
  void noteOpened() {
    if (_api == null) return;
    final last = _lastPullAt;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 3)) {
      return;
    }
    unawaited(pullNow());
  }

  DateTime? _lastPullAt;

  Future<void> _flushPushes() async {
    final api = _api;
    if (api == null || _pushing) return;
    _pushing = true;
    notifyListeners();
    try {
      await _retryPendingDeletes();
      var tried = _pushQueue.length;
      while (_pushQueue.isNotEmpty && tried-- > 0) {
        final id = _pushQueue.first;
        _pushQueue.remove(id);
        try {
          await _push(api, id);
          _noteErrors.remove(id);
          _unsentSince.remove(id);
          if (_noteErrors.isEmpty) _pushError = null;
        } catch (error) {
          // 送れなかったノートは次の機会にもう一度送る。
          _pushQueue.add(id);
          _noteErrors[id] = '$error';
          _pushError = '送信できませんでした: $error';
          debugPrint('Home sync push failed: $error');
          // サーバーが答えた失敗(そのノートだけの問題)なら次のノートへ。つながらないなら中断。
          if (error is! HomeServerException || error.statusCode == null) break;
        }
      }
      _persistQueue();
      if (_pushQueue.isEmpty) lastSyncAt = DateTime.now();
    } finally {
      _pushing = false;
      notifyListeners();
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

  static int _ms(Object? iso) =>
      iso is String ? (DateTime.tryParse(iso)?.millisecondsSinceEpoch ?? 0) : 0;

  /// サーバーの行に付ける印。この印があるデータは、版を持つ新しい端末が書いたもの。
  /// (古い端末が書き直すと、この印は消える)
  static const _marker = 'crdt';

  static Map<String, dynamic> _plain(Object? data) => {
        for (final e in (data as Map).entries)
          if (e.key != _marker) '${e.key}': e.value,
      };

  static bool _hasMarker(Object? data) => data is Map && data[_marker] == 1;

  /// 混ぜた結果を、手元の保存時刻より新しい「更新」として書く内容にする。
  static Map<String, dynamic> _touched(
      Map<String, dynamic> merged, Map<String, dynamic>? fresh, int remoteEdited) {
    final base = fresh == null ? 0 : _ms(fresh['updated']) + 1;
    return merged
      ..['updated'] = DateTime.fromMillisecondsSinceEpoch(max(base, remoteEdited))
          .toIso8601String();
  }

  /// ノートを送る。サーバーの内容を取り、混ぜてから送る(手元に無い内容を上書きで消さない)。
  Future<void> _push(HomeSyncApi api, String noteId) async {
    final state = _state!;
    var json = local.localDocumentJson(noteId);
    if (json == null || json['sync'] == false) return;

    // ページが参照する画像を先に置く(受け取った側で画像が欠けないように)。
    for (final key in local.imageKeysOfJson(json)) {
      if (state.get('blob:$key') == true) continue;
      final bytes = local.imageBytes(key);
      if (bytes == null) continue;
      await api.uploadBlob(key, bytes);
      await state.put('blob:$key', true);
    }

    final edited = _ms(json['updated']);
    final changed = <String>[];
    final serverPages = <String, Map<String, dynamic>>{};
    final fragPages = <Map<String, dynamic>>[];
    final tombs = <String, String>{};
    for (final page in json['pages'] as List? ?? const []) {
      if (page is! Map) continue;
      final pageId = page['id'] as String;
      if (state.get('page:$pageId') == jsonFingerprint(page)) continue;
      changed.add(pageId);
      final record = await api.get('pages', HomeSyncApi.recordId('p:$pageId'));
      final data = record?['data'];
      if (record == null) continue;
      if (record['deleted'] == true) {
        if (!_hasMarker(data)) {
          tombs[pageId] = Hlc.fromMillis((record['edited'] as num?)?.toInt() ?? 0);
        }
        continue;
      }
      if (data is! Map) continue;
      final plain = _plain(data);
      serverPages[pageId] = plain;
      fragPages.add(_hasMarker(data)
          ? plain
          : DocCrdt.adoptLegacyPage(
              plain, page, (record['edited'] as num?)?.toInt() ?? 0));
    }

    // ノート情報。ページか情報に未送信の変更があるときだけ、サーバーの分を取る。
    final metaNow = metaOf(json);
    Map<String, dynamic>? serverMeta;
    var metaFrag = <String, dynamic>{};
    final needMeta = changed.isNotEmpty ||
        state.get('meta:$noteId') != jsonFingerprint(metaNow);
    if (needMeta) {
      final record = await api.get('notes', HomeSyncApi.recordId('n:$noteId'));
      final data = record?['meta'];
      if (record != null && record['deleted'] != true && data is Map) {
        serverMeta = _plain(data);
        metaFrag = Map<String, dynamic>.of(serverMeta)..remove('pageIds');
        if (!_hasMarker(data)) {
          metaFrag = DocCrdt.adoptLegacyMeta(metaFrag, json,
              (record['edited'] as num?)?.toInt() ?? 0);
        }
      }
    }
    final frag = <String, dynamic>{
      ...metaFrag,
      'pages': fragPages,
      'pagesGone': {
        ...(metaFrag['pagesGone'] as Map? ?? const {}).cast<String, String>(),
        ...tombs,
      },
    };
    if (frag['pagesGone'] is Map && (frag['pagesGone'] as Map).isEmpty) {
      frag.remove('pagesGone');
    }
    Hlc.shared.observe(DocCrdt.maxVersion(frag));

    final gc = DocCrdt.gcBefore();
    final merged = DocCrdt.mergeDoc(json, frag, gcBeforeMs: gc);
    if (!DocCrdt.deepEq(merged, json)) {
      // 混ぜた結果を手元にも書く(書く直前の最新の内容とも混ぜる)。
      var wrote = false;
      await local.mergeLocalDocumentJson(noteId, (fresh) async {
        if (fresh == null) return null;
        final m = DocCrdt.mergeDoc(fresh, frag, gcBeforeMs: gc);
        if (DocCrdt.deepEq(m, fresh)) return null;
        wrote = true;
        return _touched(m, fresh, edited);
      });
      if (wrote) _remoteChanges.add(noteId);
      json = local.localDocumentJson(noteId) ?? json;
    }

    final pages = {
      for (final page in json['pages'] as List? ?? const [])
        if (page is Map) page['id'] as String: page,
    };
    for (final pageId in changed) {
      final page = pages[pageId];
      if (page == null) continue;
      final hash = jsonFingerprint(page);
      final server = serverPages[pageId];
      if (server == null || jsonFingerprint(server) != hash) {
        await api.upsert('pages', HomeSyncApi.recordId('p:$pageId'), {
          'note_id': noteId,
          'page_id': pageId,
          'data': {...page, _marker: 1},
          'edited': edited,
          'deleted': false,
          'device': _device,
        });
      }
      await state.put('page:$pageId', hash);
    }

    // 消したページ(墓石がある)は、古い端末のために「消した」行も書く。
    final pageIds = pages.keys.toList();
    final previous =
        (state.get('pages:$noteId') as List?)?.cast<String>() ?? const [];
    final gone = (json['pagesGone'] as Map? ?? const {});
    for (final removed in previous) {
      if (pages.containsKey(removed) || !gone.containsKey(removed)) continue;
      await api.upsert('pages', HomeSyncApi.recordId('p:$removed'), {
        'note_id': noteId,
        'page_id': removed,
        'data': <String, dynamic>{_marker: 1},
        'edited': edited,
        'deleted': true,
        'device': _device,
      });
      await state.delete('page:$removed');
    }
    await state.put('pages:$noteId', pageIds);

    final meta = metaOf(json);
    final metaHash = jsonFingerprint(meta);
    if (needMeta &&
        (serverMeta == null || jsonFingerprint(serverMeta) != metaHash)) {
      await api.upsert('notes', HomeSyncApi.recordId('n:$noteId'), {
        'note_id': noteId,
        'meta': {...meta, _marker: 1},
        'edited': edited,
        'deleted': false,
        'device': _device,
      });
    }
    await state.put('meta:$noteId', metaHash);
  }

  /// ノートを消したとき、または同期をオフにしたとき。他の端末からも消える。
  /// 送れなかったときは `pendingDelete:` に残し、次の送信・起動のときにやり直す。
  Future<void> removeRemote(String noteId, Iterable<String> imageKeys) async {
    final api = _api;
    if (api == null) return;
    if (_mirror) {
      await _askHost(
          'sync.remove', {'id': noteId, 'images': imageKeys.toList()});
      return;
    }
    _pushQueue.remove(noteId);
    _unsentSince.remove(noteId);
    _noteErrors.remove(noteId);
    final state = _state!;
    await state.put('pendingDelete:$noteId', {
      'images': imageKeys.toList(),
      'pages': (state.get('pages:$noteId') as List?)?.cast<String>() ??
          const <String>[],
    });
    await _runPendingDelete(api, noteId);
  }

  Future<void> _runPendingDelete(HomeSyncApi api, String noteId) async {
    final state = _state!;
    final pending = state.get('pendingDelete:$noteId');
    if (pending is! Map) {
      await state.delete('pendingDelete:$noteId');
      return;
    }
    try {
      await api.upsert('notes', HomeSyncApi.recordId('n:$noteId'), {
        'note_id': noteId,
        'meta': <String, dynamic>{},
        'edited': DateTime.now().millisecondsSinceEpoch,
        'deleted': true,
        'device': _device,
      });
      for (final pageId in (pending['pages'] as List? ?? const []).cast<String>()) {
        await api.delete('pages', HomeSyncApi.recordId('p:$pageId'));
        await state.delete('page:$pageId');
      }
      // ほかのノートが使っている画像(貼り付けで共有されたもの)は、サーバーからも消さない。
      final shared = _imageKeysUsedByOthers(noteId);
      for (final key in (pending['images'] as List? ?? const []).cast<String>()) {
        if (shared.contains(key)) continue;
        await api.deleteBlob(key);
        await state.delete('blob:$key');
      }
      await state.delete('pages:$noteId');
      await state.delete('meta:$noteId');
      await state.delete('pendingDelete:$noteId');
      _otherError = null;
    } catch (error) {
      _otherError = '削除を送れませんでした: $error';
      notifyListeners();
    }
  }

  /// 送れていない削除を、もう一度試す。
  Future<void> _retryPendingDeletes() async {
    final api = _api;
    final state = _state;
    if (api == null || state == null) return;
    for (final key in [
      for (final k in state.keys)
        if ('$k'.startsWith('pendingDelete:')) '$k',
    ]) {
      await _runPendingDelete(api, key.substring('pendingDelete:'.length));
    }
  }

  /// [exceptNoteId] 以外の(手元にある)ノートが参照している画像のキー。
  Set<String> _imageKeysUsedByOthers(String exceptNoteId) {
    final keys = <String>{};
    for (final id in local.localDocumentIds()) {
      if (id == exceptNoteId) continue;
      final json = local.localDocumentJson(id);
      if (json != null) keys.addAll(local.imageKeysOfJson(json));
    }
    return keys;
  }

  /// 送り済みの印(`blob:`)がある画像が、サーバーから消えていたら、印を外して送り直す。
  /// (サーバー側の事情で消えた・送り済みと誤記録した画像が、他の端末に届かないままになるのを防ぐ)
  /// 重いので、前回から10分以内なら何もしない。
  Future<void> repairBlobs() async {
    final api = _api;
    final state = _state;
    if (api == null || state == null || _mirror) return;
    final last = _lastBlobCheck;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 10)) {
      return;
    }
    _lastBlobCheck = DateTime.now();
    try {
      final onServer = await api.listIds('blobs');
      for (final id in local.localDocumentIds().toList()) {
        final json = local.localDocumentJson(id);
        if (json == null || json['sync'] == false) continue;
        var missing = false;
        for (final key in local.imageKeysOfJson(json)) {
          if (state.get('blob:$key') != true) continue;
          if (onServer.contains(HomeSyncApi.recordId('b:$key'))) continue;
          await state.delete('blob:$key');
          missing = true;
        }
        if (missing) schedulePush(id);
      }
    } catch (error) {
      debugPrint('Home sync blob check failed: $error');
    }
  }

  DateTime? _lastBlobCheck;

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
    var changed = false; // 画面を更新する理由になる変化
    var activity = false; // 短い間隔で受信し続ける理由になる変化(他の端末の書き込み)
    try {
      // 位置は「更新時刻と id の組」。1回の取得ごと(バッチごと)に保存するので、
      // 途中で失敗しても、そこから続けられる。
      Future<void> pull(
        String name,
        int perPage,
        Future<void> Function(List<Map<String, dynamic>> batch) apply,
      ) =>
          api.pullSince(
            name,
            since: state.get('cursor:$name') as String? ?? '',
            sinceId: state.get('cursorId:$name') as String? ?? '',
            perPage: perPage,
            onBatch: (batch) async {
              await apply(batch);
              await state.put('cursor:$name', batch.last['updated'] as String);
              await state.put('cursorId:$name', batch.last['id'] as String? ?? '');
            },
          );

      // 受け取りに失敗したノート(壊れた行など)で、受信全体を止めない。
      Future<void> applyNote(
          String noteId,
          Map<String, dynamic>? meta,
          List<Map<String, dynamic>> pages) async {
        try {
          await _applyRemote(api, noteId, meta, pages);
          await state.delete('failed:$noteId');
        } catch (error) {
          debugPrint('Home sync apply failed for note $noteId: $error');
          await state.put('failed:$noteId', DateTime.now().millisecondsSinceEpoch);
          _pullError = '一部のノートを受信できませんでした: $error';
        }
      }

      _pullError = null;
      await _retryFailedNotes(api, applyNote);

      await pull('notes', 100, (batch) async {
        changed = true;
        for (final record in batch) {
          if (record['device'] != _device) activity = true;
          await applyNote(record['note_id'] as String, record, const []);
        }
      });
      // ページは大きいので、少しずつ取る。
      await pull('pages', 20, (batch) async {
        changed = true;
        final byNote = <String, List<Map<String, dynamic>>>{};
        for (final record in batch) {
          if (record['device'] != _device) activity = true;
          (byNote[record['note_id'] as String] ??= []).add(record);
        }
        for (final e in byNote.entries) {
          await applyNote(e.key, null, e.value);
        }
      });
      await pull('kv', 100, (batch) async {
        for (final record in batch) {
          final device = record['device'];
          if (device != _device && !_serverDevices.contains(device)) {
            activity = true;
            changed = true;
          }
          try {
            await _receiveKv(record);
          } catch (error) {
            debugPrint('Home sync kv failed for ${record['key']}: $error');
          }
        }
      });

      if (activity) _markSyncActivity();
      _lastPullAt = DateTime.now();
      lastSyncAt = DateTime.now();
      if (state.keys.any((k) => '$k'.startsWith('pendingKv:'))) {
        unawaited(_flushPendingKv());
      }
      for (final callback in _afterPull) {
        unawaited(callback().catchError((Object error) {
          debugPrint('Home sync after-pull task failed: $error');
        }));
      }
    } catch (error) {
      _pullError = '受信できませんでした: $error';
      debugPrint('Home sync pull failed: $error');
    } finally {
      _pulling = false;
      // 何も届かなかった受信では画面を作り直さない(数秒ごとの再描画を避ける)。
      if (changed || hadError != (lastError != null)) notifyListeners();
    }
  }

  /// 前回、受け取りに失敗したノートを、サーバーから取り直して試す。
  Future<void> _retryFailedNotes(
      HomeSyncApi api,
      Future<void> Function(String, Map<String, dynamic>?,
              List<Map<String, dynamic>>)
          applyNote) async {
    final state = _state!;
    for (final key in [
      for (final k in state.keys)
        if ('$k'.startsWith('failed:')) '$k',
    ]) {
      final noteId = key.substring('failed:'.length);
      // 直らない行を毎回つつかない(前回から5分たつまで待つ)。
      final at = state.get(key);
      if (at is int &&
          DateTime.now().millisecondsSinceEpoch - at < 5 * 60 * 1000) {
        continue;
      }
      try {
        final meta = await api.get('notes', HomeSyncApi.recordId('n:$noteId'));
        final pages = await api.list('pages',
            filter: 'note_id = "$noteId"', sort: 'updated', limit: 500);
        await applyNote(noteId, meta, pages);
      } catch (error) {
        debugPrint('Home sync retry failed for note $noteId: $error');
      }
    }
  }

  /// kv の1行を、キーの頭に合う受け口へ渡す。受け口がまだ無ければ取っておく。
  Future<void> _receiveKv(Map<String, dynamic> record) async {
    final key = record['key'] as String? ?? '';
    final data = record['data'];
    // 配列で書かれたもの(秘書の声かけ・承認待ち)は {"items": [...]} にして渡す。
    final value = record['deleted'] == true || (data is! Map && data is! List)
        ? null
        : data is List
            ? <String, dynamic>{'items': data}
            : (data as Map).cast<String, dynamic>();
    if (key.startsWith('groupQuiz:')) {
      await local.putLocalGroupQuiz(key.substring('groupQuiz:'.length), value);
      return;
    }
    final entry = _handlerFor(key);
    if (entry != null) {
      await _deliverKv(key, value, record, entry.value, entry.key);
      return;
    }
    _unhandledKv[key] = (value, record);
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

    // ノート情報から、手元に無いページを取りに行く(通信は書き込みの順番待ちの前に済ませる)。
    final records = [...pageRecords];
    final metaData = metaRecord?['meta'];
    final metaPlain =
        metaData is Map ? _plain(metaData) : <String, dynamic>{};
    final pageIds = (metaPlain['pageIds'] as List? ?? const []).cast<String>();
    if (metaRecord != null) {
      final gone = (metaPlain['pagesGone'] as Map? ?? const {});
      final have = {
        for (final page in localJson?['pages'] as List? ?? const [])
          if (page is Map) page['id'],
        for (final record in pageRecords) record['page_id'],
      };
      for (final id in pageIds) {
        if (have.contains(id) || gone.containsKey(id)) continue;
        final record = await api.get('pages', HomeSyncApi.recordId('p:$id'));
        if (record == null || record['deleted'] == true) continue;
        if (record['data'] is! Map) continue;
        records.add(record);
      }
    }

    // 受け取った内容を、部品ごとの混ぜ合わせの入力(断片)にする。
    final localPages = {
      for (final page in localJson?['pages'] as List? ?? const [])
        if (page is Map) page['id'] as String: page,
    };
    final rawPages = <String, Map<String, dynamic>>{};
    final fragPages = <String, Map<String, dynamic>>{};
    final tombs = <String, String>{};
    var remoteEdited = 0;
    for (final record in records) {
      final pageId = record['page_id'] as String;
      final edited = (record['edited'] as num?)?.toInt() ?? 0;
      remoteEdited = max(remoteEdited, edited);
      final data = record['data'];
      if (record['deleted'] == true) {
        // 新しい端末の「消した」行は、ノート情報の pagesGone(版つき)で伝わる。
        if (!_hasMarker(data)) tombs[pageId] = Hlc.fromMillis(edited);
        continue;
      }
      if (data is! Map) continue;
      final plain = _plain(data);
      rawPages[pageId] = plain;
      fragPages[pageId] = _hasMarker(data)
          ? plain
          : DocCrdt.adoptLegacyPage(plain, localPages[pageId], edited);
    }
    var metaFrag = <String, dynamic>{};
    if (metaRecord != null) {
      final edited = (metaRecord['edited'] as num?)?.toInt() ?? 0;
      remoteEdited = max(remoteEdited, edited);
      metaFrag = Map<String, dynamic>.of(metaPlain)..remove('pageIds');
      if (!_hasMarker(metaData)) {
        metaFrag = DocCrdt.adoptLegacyMeta(
            metaFrag, localJson == null ? null : metaOf(localJson), edited);
      }
    }
    // ノート情報の並び(古い端末のページは z を持たない)の順にそろえる。
    final ordered = <Map<String, dynamic>>[
      for (final id in pageIds)
        if (fragPages[id] != null) fragPages[id]!,
      for (final e in fragPages.entries)
        if (!pageIds.contains(e.key)) e.value,
    ];
    final frag = <String, dynamic>{
      ...metaFrag,
      'pages': ordered,
      'pagesGone': {
        ...(metaFrag['pagesGone'] as Map? ?? const {}).cast<String, String>(),
        ...tombs,
      },
    };
    if ((frag['pagesGone'] as Map).isEmpty) frag.remove('pagesGone');
    Hlc.shared.observe(DocCrdt.maxVersion(frag));

    // 読み込み・混ぜ合わせ・書き込みを一続きにする(その間に自分が保存した分を、古い内容で消さない)。
    final gc = DocCrdt.gcBefore();
    var wrote = false;
    Map<String, dynamic>? result;
    await local.mergeLocalDocumentJson(noteId, (fresh) async {
      if (fresh != null && fresh['sync'] == false) return null;
      Map<String, dynamic> merged;
      if (fresh == null) {
        if (frag['id'] == null || frag['title'] == null) return null;
        merged = DocCrdt.mergeDoc(const <String, dynamic>{}, frag,
            gcBeforeMs: gc);
        merged = _touched(merged, null, remoteEdited);
        result = merged;
        wrote = true;
        return merged;
      }
      merged = DocCrdt.mergeDoc(fresh, frag, gcBeforeMs: gc);
      result = merged;
      if (DocCrdt.deepEq(merged, fresh)) return null;
      wrote = true;
      return _touched(merged, fresh, remoteEdited);
    });
    final merged = result;
    if (merged == null) return;

    // サーバーと同じになったページは「送り済み」。違うもの(手元にだけ足した分など)は送る。
    var needPush = false;
    final mergedPages = {
      for (final page in merged['pages'] as List? ?? const [])
        if (page is Map) page['id'] as String: page,
    };
    for (final entry in rawPages.entries) {
      final page = mergedPages[entry.key];
      if (page == null) {
        await state.delete('page:${entry.key}');
        continue;
      }
      final hash = jsonFingerprint(page);
      if (hash == jsonFingerprint(entry.value)) {
        await state.put('page:${entry.key}', hash);
      } else {
        needPush = true;
      }
    }
    if (metaRecord != null &&
        jsonFingerprint(metaOf(merged)) != jsonFingerprint(metaPlain)) {
      needPush = true;
    }
    await state.put('pages:$noteId', mergedPages.keys.toList());
    if (wrote) _remoteChanges.add(noteId);
    if (needPush) schedulePush(noteId);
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
      _otherError = '送信できませんでした: $error';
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

  /// このファイルはサーバーに置いてある(送った・取ってきた)ことが分かっているか。
  /// 手元のファイルを消してよいかの判断に使う(送っていないものは消さない)。
  bool isBlobOnServer(String key) => _state?.get('blob:$key') == true;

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

  /// Firebaseから移してきた画像などを、自宅サーバーにも置く。置けた(すでにあった)ら true。
  Future<bool> uploadImage(String key, Uint8List bytes) async {
    final api = _api;
    if (api == null) return false;
    if (_state?.get('blob:$key') == true) return true;
    try {
      await api.uploadBlob(key, bytes);
      await _state?.put('blob:$key', true);
      return true;
    } catch (error) {
      debugPrint('Home sync image upload failed: $error');
      return false;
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
    _clockSave?.cancel();
    _remoteChanges.close();
    if (_api != null) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
