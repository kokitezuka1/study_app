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
    _startClock(_device);
    _api = HomeSyncApi(HomeServerClient(config), homeServerSyncKey);
    WidgetsBinding.instance.addObserver(this);
    ready = _initialSync();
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
    try {
      while (_pushQueue.isNotEmpty) {
        final id = _pushQueue.first;
        _pushQueue.remove(id);
        try {
          await _push(api, id);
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
    _clockSave?.cancel();
    _remoteChanges.close();
    if (_api != null) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
