import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/widgets.dart';

import '../ink/ink_geometry.dart' show InkPattern;
import '../ink/pen_case.dart';
import '../ink/pen_style.dart';
import '../models/models.dart';
import '../state/document_controller.dart'
    show stickerColors, penColors, TextDefaults;
import '../widgets/toolbar_customize.dart' show ToolbarItem, ToolbarLayout;
import 'agenda_service.dart';
import 'app_boxes.dart';
import 'chat_edit_tools.dart';
import 'claude_service.dart';
import 'flashcards.dart';
import 'folder_store.dart';
import 'home_sync_api.dart';
import 'home_sync_engine.dart';
import 'image_sync.dart' show referencedImageKeys;
import 'import_service.dart';
import 'notebook_template.dart';
import 'pen_style_store.dart';
import 'pencil_input_service.dart';
import 'repository.dart';
import 'sapuri_service.dart';
import 'secretary_service.dart';
import 'study_goals.dart';
import 'theme_service.dart';
import 'toc_service.dart';

part 'secretary_action_defs.dart';
part 'secretary_pdf_actions.dart';
part 'secretary_snapshots.dart';

/// 秘書(家のサーバーの secretaryd・MCP・Remote Control)が、アプリの中を操作するための「命令の口」。
/// 仕様は docs/secretary-app-actions-spec.md。
///
/// 通り道は同期の kv だけ(サーバーの変更なし):
/// - `secretary:appActions`  アプリが書く: 命令の一覧と指紋(version)
/// - `secretary:appcmd:<id>` 秘書が書く: 命令
/// - `secretary:appres:<id>` アプリが書く: 結果(running → done / failed)
/// - `secretary:appsnap:<token>` アプリが書く: 触る前の控え(戻す命令の材料)
/// - `secretary:presence:<端末>` アプリが書く: どの端末が前面にあるか
///
/// 守ること:
/// - 書く命令は、実行の直前に触るものの控えを kv に書き、結果に「戻す命令」(restore_snapshot)を付ける。
/// - 完全な削除はしない(ノートの削除はゴミ箱へ)。自宅サーバーの設定・合言葉・同期のオン/オフは触らない。
/// - 同じ命令を2台が実行しても壊れない(作るものの id は命令の id から決め、「〜にする」の形で書く)。
/// - 実行はアプリ自身の処理を通す(ノートは [StudyRepository.editDocument] = 編集画面と同じ版付けの保存)。

/// 命令を実行できなかった理由(日本語1行)。結果の `error` になる。
class ActionError implements Exception {
  ActionError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 命令の実行結果(`summary` は日本語1行、`data` は読む命令の結果や作ったものの id)。
class ActionOutcome {
  const ActionOutcome(this.summary, {this.data});
  final String summary;
  final Map<String, dynamic>? data;
}

/// 命令の下ごしらえ。引数を確かめ、触るものの控えの対象([capture])を決める。
/// 実行([run])は、控えを kv に書いたあとに呼ばれる。
class ActionPlan {
  const ActionPlan(
      {this.capture = const [], required this.run, this.keepSnapshot = false});

  /// 読むだけの命令: 控えなしで結果を返す。
  ActionPlan.read(ActionOutcome Function() result)
      : capture = const [],
        keepSnapshot = false,
        run = (() async => result());

  /// 触るものの記述(`{t: 'doc', id: ...}` など)。実行前の中身を控えに取る。
  final List<Map<String, dynamic>> capture;
  final Future<ActionOutcome> Function() run;

  /// 同じ命令のやり直し(すでに実行済み)で、最初の控えをそのまま使う(上書きしない)。
  /// 控えが見つからなければ、控えなしで結果を返す。
  final bool keepSnapshot;
}

typedef ActionHandler = Future<ActionPlan> Function(
    ActionContext ctx, Map<String, dynamic> args);

/// 命令の登録表の1行。
class SecretaryAppAction {
  const SecretaryAppAction({
    required this.name,
    required this.description,
    required this.args,
    required this.handler,
    this.readOnly = false,
    this.needsDevice = false,
  });

  final String name;

  /// 日本語1行の説明(秘書の頭脳に渡る)。
  final String description;

  /// 引数の型。`{名前: {type, description, required?, enum?}}`。
  final Map<String, Map<String, dynamic>> args;

  /// 読むだけ(控えなし・データを変えない)。
  final bool readOnly;

  /// 端末ごとのもの(画面を開く・設定)。`device` の指定が要る。
  final bool needsDevice;
  final ActionHandler handler;

  Map<String, dynamic> toCatalog() => {
        'name': name,
        'description': description,
        'args': args,
        'readOnly': readOnly,
        'needsDevice': needsDevice,
      };
}

/// 命令1回の実行の文脈。
class ActionContext {
  ActionContext(this.svc, this.cmdId, this.now);

  final SecretaryActions svc;
  final String cmdId;
  final DateTime now;
  int _serial = 0;

  StudyRepository get repo => svc.repo;
  SecretaryBackend get backend => svc.backend;

  /// 新しく作るものの id(`<命令id>-<連番>`)。同じ命令を2回実行しても、同じ id になる。
  String newId() => '$cmdId-${++_serial}';

  /// ノート(無ければ「見つかりません」)。
  StudyDocument doc(String? id) {
    if (id == null || id.isEmpty) throw ActionError('ノートの id が必要です');
    final doc = repo.documentById(id);
    if (doc == null) throw ActionError('ノートが見つかりません: $id');
    return doc;
  }
}

/// 家のサーバーへの読み書き(テストでは差し替える)。
abstract class SecretaryBackend implements ChatEditBackend {
  /// この端末の id。
  String get device;

  /// キーの頭が [prefix] の kv(`[{key, data}]`)。新しい順。読めなければ空。
  Future<List<Map<String, dynamic>>> listKv(String prefix, {int limit = 200});

  /// 家のサーバーの blobs(ファイル置き場)にあるファイルのバイト列。無ければ null。
  /// つながっていなければ例外。
  Future<Uint8List?> downloadBlob(String key);
}

/// アプリの家のサーバー同期につなぐ本物。
class HomeSecretaryBackend extends HomeChatEditBackend
    implements SecretaryBackend {
  HomeSecretaryBackend(super.repo);

  @override
  String get device => repo.homeSync.device;

  @override
  Future<Uint8List?> downloadBlob(String key) async {
    final api = repo.homeSync.api;
    if (api == null) throw ActionError('自宅サーバーにつながっていません');
    return api.downloadBlob(key);
  }

  @override
  Future<List<Map<String, dynamic>>> listKv(String prefix,
      {int limit = 200}) async {
    final api = repo.homeSync.api;
    if (api == null) return const [];
    try {
      final rows = await api.list('kv',
          filter: 'key ~ "$prefix" && deleted != true', limit: limit);
      return [
        for (final r in rows)
          if ('${r['key']}'.startsWith(prefix) && r['data'] is Map)
            {'key': '${r['key']}', 'data': r['data']},
      ];
    } catch (_) {
      return const [];
    }
  }
}

class SecretaryActions with WidgetsBindingObserver {
  SecretaryActions({
    required this.repo,
    required this.backend,
    DateTime Function()? clock,
    Future<StudyPage> Function(String pageId, NotebookPageTemplate template,
            double width, double height)?
        pageMaker,
  })  : clock = clock ?? DateTime.now,
        _pageMaker = pageMaker {
    actions = buildSecretaryActions();
  }

  final StudyRepository repo;
  final SecretaryBackend backend;
  DateTime Function() clock;
  final Future<StudyPage> Function(String pageId, NotebookPageTemplate template,
      double width, double height)? _pageMaker;

  late final List<SecretaryAppAction> actions;

  /// 画面を開く口(ライブラリ画面が付ける)。開けなければ [ActionError] を投げる。
  static Future<void> Function(Map<String, dynamic> args)? openHandler;

  /// 目次づくりのAIの口(テストで差し替える。無ければ自宅サーバーの Claude)。
  static Future<String> Function(String prompt)? tocAsk;

  /// 設定の反映先(main が付ける)。無ければ保存だけ行う。
  static ThemeService? themeService;
  static PencilInputService? pencilInput;

  /// 命令の期限の既定(`expires` が無いとき、`at` からこの時間)。
  static const defaultExpiry = Duration(hours: 24);

  /// 複数の端末が同時に受けたとき、最後に running を書いた端末だけが実行するための待ち。
  Duration claimSettle = const Duration(milliseconds: 1000);

  /// 自分の running が止まったまま残っているとき、やり直してよいと見なす時間
  /// (作るものの id は命令の id から決まるので、やり直しても1つのまま)。
  Duration staleRunning = const Duration(minutes: 10);

  /// 実行中の間、running の `at` を書き直す間隔(長い命令が「止まった」と見なされないように)。
  Duration runningHeartbeat = const Duration(minutes: 1);

  /// PDFを画像のページにする口(テストで差し替える。無ければアプリの取り込みと同じ [ImportService])。
  static Future<PdfPages> Function(Uint8List bytes)? pdfRenderer;

  /// 前面の間、presence を書き直す間隔。
  Duration presenceEvery = const Duration(minutes: 5);

  static const cmdPrefix = 'secretary:appcmd:';
  static const resPrefix = 'secretary:appres:';
  static const snapPrefix = 'secretary:appsnap:';
  static const presencePrefix = 'secretary:presence:';
  static const catalogKey = 'secretary:appActions';

  /// 控えの大きさの上限(これを超える操作は、戻せないので実行しない)。
  static const maxSnapshotBytes = 4 * 1024 * 1024;

  /// 結果の data の大きさの上限(超えたら削る)。
  static const maxDataBytes = 200 * 1024;

  HomeSyncEngine? _engine;
  Timer? _presenceTimer;
  bool _foreground = true;

  // ---- 組み立て・起動 ----

  /// 同期エンジンにつなぐ(ホストのウィンドウだけ)。命令を受け取り、起動前に届いていた分も実行する。
  void attach(HomeSyncEngine engine) {
    if (!engine.enabled || _engine != null) return;
    _engine = engine;
    engine.onKv(cmdPrefix, (id, value, record) async {
      if (value == null) return;
      await receive(id, value);
    });
    engine.onKv(resPrefix, (id, value, record) async => noteResult(id, value));
    unawaited(engine.ready.catchError((_) {}).then((_) => start()));
  }

  bool _started = false;

  /// 一覧を書き、presence を書き、サーバーに溜まっている未実行の命令を実行する。
  Future<void> start() async {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    await publishCatalog();
    await writePresence();
    _armPresence();
    await scanPending();
  }

  void dispose() {
    _presenceTimer?.cancel();
    if (_started) WidgetsBinding.instance.removeObserver(this);
    _started = false;
  }

  // ---- 命令の一覧 ----

  /// 一覧(`secretary:appActions` の中身)。`version` は一覧の指紋。
  Map<String, dynamic> catalog() {
    final list = [for (final a in actions) a.toCatalog()];
    return {
      'version': jsonFingerprint(list),
      'updated': SecretaryService.jstIso(clock()),
      'actions': list,
    };
  }

  /// 一覧が変わっていれば(または無ければ)書く。書いたら true。
  Future<bool> publishCatalog() async {
    final now = catalog();
    Map<String, dynamic>? current;
    try {
      current = await backend.readKv(catalogKey);
    } catch (_) {
      current = null;
    }
    if (current != null && current['version'] == now['version']) return false;
    await backend.writeKv(catalogKey, now);
    return true;
  }

  // ---- presence(どの端末が前面にあるか) ----

  Future<void> writePresence({bool? foreground}) async {
    if (foreground != null) _foreground = foreground;
    var name = '';
    try {
      name = Platform.localHostname;
    } catch (_) {}
    await backend.writeKv('$presencePrefix${backend.device}', {
      'at': SecretaryService.jstIso(clock()),
      'foreground': _foreground,
      'platform': defaultTargetPlatform.name,
      'name': name,
    });
  }

  void _armPresence() {
    _presenceTimer?.cancel();
    _presenceTimer = null;
    if (!_foreground) return;
    _presenceTimer = Timer.periodic(presenceEvery, (_) {
      if (_foreground) unawaited(writePresence());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(writePresence(foreground: true));
      _armPresence();
      // 裏にいる間に届いて、受け取れていなかった命令があれば実行する。
      unawaited(scanPending());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _presenceTimer?.cancel();
      _presenceTimer = null;
      if (_foreground) unawaited(writePresence(foreground: false));
    }
  }

  // ---- 命令を受ける ----

  /// 結果を、受け取った順に覚える(ほかの端末が実行中・実行済みの命令を、サーバーに聞かずに分かる)。
  final Map<String, Map<String, dynamic>> _results = {};

  @visibleForTesting
  void noteResult(String id, Map<String, dynamic>? value) {
    if (value == null) return;
    _results[id] = value;
  }

  final Set<String> _inflight = {};
  Future<void> _tail = Future.value();

  /// 命令を1つずつ(順番に)実行する。
  Future<void> receive(String id, Map<String, dynamic> cmd) {
    final done = _tail.then((_) => _process(id, cmd));
    _tail = done.catchError((Object e) {
      debugPrint('Secretary action failed for $id: $e');
    });
    return done;
  }

  /// サーバーにある、まだ結果のない命令を実行する(起動時・前面に戻ったとき)。
  Future<void> scanPending() async {
    final rows = await backend.listKv(cmdPrefix, limit: 100);
    // 古い順に。
    for (final row in rows.reversed) {
      final key = row['key'] as String;
      final data = row['data'];
      if (data is! Map) continue;
      await receive(key.substring(cmdPrefix.length), data.cast<String, dynamic>());
    }
  }

  static DateTime? _parseTime(Object? v) {
    if (v is num) {
      final n = v.toInt();
      return DateTime.fromMillisecondsSinceEpoch(n < 100000000000 ? n * 1000 : n);
    }
    if (v is String) return DateTime.tryParse(v);
    return null;
  }

  Future<void> _process(String id, Map<String, dynamic> cmd) async {
    if (id.isEmpty || _inflight.contains(id)) return;
    // 宛先が別の端末なら、手を出さない。
    final target = cmd['device'];
    final me = backend.device;
    if (target is String && target.isNotEmpty && target != me) return;
    _inflight.add(id);
    try {
      await _run(id, cmd, directed: target is String && target == me);
    } finally {
      _inflight.remove(id);
    }
  }

  Future<Map<String, dynamic>?> _resultOf(String id) async {
    final seen = _results[id];
    if (seen != null) return seen;
    try {
      final r = await backend.readKv('$resPrefix$id');
      if (r != null) _results[id] = r;
      return r;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeResult(String id, Map<String, dynamic> body) async {
    final res = {
      'id': id,
      ...body,
      'device': backend.device,
      'at': SecretaryService.jstIso(clock()),
    };
    _results[id] = res;
    await backend.writeKv('$resPrefix$id', res);
  }

  Future<void> _run(String id, Map<String, dynamic> cmd,
      {required bool directed}) async {
    // 1. もう結果がある(running / done / failed)なら手を出さない。
    final existing = await _resultOf(id);
    if (existing != null) {
      final stale = existing['state'] == 'running' &&
          existing['device'] == backend.device &&
          _isStale(existing);
      if (!stale) return;
    }
    // 2. 期限。
    final at = _parseTime(cmd['at']);
    final expires = _parseTime(cmd['expires']) ?? at?.add(defaultExpiry);
    if (expires != null && clock().isAfter(expires)) {
      await _writeResult(id, {
        'state': 'failed',
        'ok': false,
        'summary': '期限が切れていたので実行しませんでした',
        'error': '期限切れ',
      });
      return;
    }
    // 3. 命令の中身。
    final name = cmd['action'];
    final action = name is String ? _find(name) : null;
    if (action == null) {
      await _writeResult(id, {
        'state': 'failed',
        'ok': false,
        'summary': '知らない命令です: $name',
        'error': '知らない命令: $name',
      });
      return;
    }
    final rawArgs = cmd['args'];
    final args = rawArgs is Map
        ? Map<String, dynamic>.from(rawArgs)
        : <String, dynamic>{};
    if (action.needsDevice && !directed) {
      await _writeResult(id, {
        'state': 'failed',
        'ok': false,
        'summary': '${action.name} は端末(device)の指定が必要です',
        'error': 'device の指定が必要です',
      });
      return;
    }
    // 4. 先に running を書いて、実行する端末を決める(ほかの端末は running を見たら手を出さない)。
    await _writeResult(id, {'state': 'running', 'ok': false});
    if (!directed && claimSettle > Duration.zero) {
      await Future<void>.delayed(claimSettle);
      // 書いたあとの、サーバー上の最新を読む(覚えている自分の結果ではなく)。
      Map<String, dynamic>? now;
      try {
        now = await backend.readKv('$resPrefix$id');
      } catch (_) {
        now = null;
      }
      if (now != null) _results[id] = now;
      if (now != null && now['device'] != backend.device) return;
    }
    // 5. 実行(長い命令の間は、running の at を書き直して「まだ動いている」と示す)。
    final ctx = ActionContext(this, id, clock());
    String? token;
    var active = true;
    Future<void> beat = Future.value();
    final heartbeat = runningHeartbeat > Duration.zero
        ? Timer.periodic(runningHeartbeat, (_) {
            if (!active) return;
            beat = beat.then((_) async {
              if (!active) return;
              try {
                await _writeResult(id, {'state': 'running', 'ok': false});
              } catch (_) {}
            });
          })
        : null;
    Future<void> stopBeat() async {
      active = false;
      heartbeat?.cancel();
      await beat;
    }

    try {
      validateArgs(action.args, args);
      final plan = await action.handler(ctx, args);
      Map<String, dynamic>? inverse;
      if (!action.readOnly && plan.capture.isNotEmpty) {
        token = await _writeSnapshot(ctx, action.name, plan.capture);
        inverse = {
          'action': 'restore_snapshot',
          'args': {'token': token},
        };
      } else if (plan.keepSnapshot && !action.readOnly) {
        if (await readSnapshot(id) != null) {
          inverse = {
            'action': 'restore_snapshot',
            'args': {'token': id},
          };
        }
      }
      final outcome = await plan.run();
      await stopBeat();
      await _writeResult(id, {
        'state': 'done',
        'ok': true,
        'summary': outcome.summary,
        if (outcome.data != null) 'data': _fit(outcome.data!),
        if (inverse != null) 'inverse': inverse,
      });
    } on ActionError catch (e) {
      await stopBeat();
      await _writeResult(id, {
        'state': 'failed',
        'ok': false,
        'summary': e.message,
        'error': e.message,
        // 途中まで変えていた場合に備えて、控えがあれば戻す命令を付ける。
        if (token != null)
          'inverse': {
            'action': 'restore_snapshot',
            'args': {'token': token},
          },
      });
    } catch (e) {
      debugPrint('Secretary action ${action.name} crashed: $e');
      await stopBeat();
      await _writeResult(id, {
        'state': 'failed',
        'ok': false,
        'summary': '${action.name} でエラーが起きました',
        'error': '$e',
        if (token != null)
          'inverse': {
            'action': 'restore_snapshot',
            'args': {'token': token},
          },
      });
    }
  }

  bool _isStale(Map<String, dynamic> running) {
    final at = _parseTime(running['at']);
    return at != null && clock().difference(at) > staleRunning;
  }

  SecretaryAppAction? _find(String name) {
    for (final a in actions) {
      if (a.name == name) return a;
    }
    return null;
  }

  /// 結果の data が大きすぎたら、長い一覧を削って `truncated` を付ける。
  Map<String, dynamic> _fit(Map<String, dynamic> data) {
    if (utf8.encode(jsonEncode(data)).length <= maxDataBytes) return data;
    final out = Map<String, dynamic>.of(data);
    for (final e in data.entries) {
      if (e.value is List) {
        var list = List<Object?>.of(e.value as List);
        while (list.length > 1 &&
            utf8.encode(jsonEncode({...out, e.key: list})).length >
                maxDataBytes) {
          list = list.sublist(0, list.length ~/ 2);
        }
        out[e.key] = list;
      }
    }
    out['truncated'] = true;
    return out;
  }

  // ---- 引数の確かめ ----

  /// 引数の型・必須・選択肢を確かめる(だめなら [ActionError])。
  static void validateArgs(
      Map<String, Map<String, dynamic>> schema, Map<String, dynamic> args) {
    for (final e in schema.entries) {
      final name = e.key;
      final spec = e.value;
      final v = args[name];
      if (v == null) {
        if (spec['required'] == true) throw ActionError('引数「$name」が必要です');
        continue;
      }
      final ok = switch (spec['type']) {
        'string' => v is String && (spec['required'] != true || v.isNotEmpty),
        'integer' => v is int || (v is double && v == v.truncateToDouble()),
        'number' => v is num,
        'boolean' => v is bool,
        'array' => v is List,
        'object' => v is Map,
        _ => true,
      };
      if (!ok) {
        throw ActionError(
            '引数「$name」の型が違います(${spec['type']} が必要。${v is String && v.isEmpty ? '空です' : '受け取った型: ${v.runtimeType}'})');
      }
      final values = spec['enum'];
      if (values is List && !values.contains(v)) {
        throw ActionError('引数「$name」は ${values.join(' / ')} のどれかにしてください');
      }
    }
  }

  // ---- 控え(スナップショット) ----

  final Map<String, Map<String, dynamic>> _snapCache = {};

  Future<String> _writeSnapshot(
      ActionContext ctx, String action, List<Map<String, dynamic>> capture) async {
    final parts = <Map<String, dynamic>>[];
    for (final d in capture) {
      parts.add({...await captureState(d), '_d': d});
    }
    final snap = {
      'token': ctx.cmdId,
      'cmd': ctx.cmdId,
      'action': action,
      'at': SecretaryService.jstIso(ctx.now),
      'device': backend.device,
      'parts': parts,
    };
    if (utf8.encode(jsonEncode(snap)).length > maxSnapshotBytes) {
      throw ActionError('触るものが大きすぎて、戻すための控えを取れないので実行しません');
    }
    _snapCache[ctx.cmdId] = snap;
    if (_snapCache.length > 20) _snapCache.remove(_snapCache.keys.first);
    await backend.writeKv('$snapPrefix${ctx.cmdId}', snap);
    return ctx.cmdId;
  }

  Future<Map<String, dynamic>?> readSnapshot(String token) async {
    final cached = _snapCache[token];
    if (cached != null) return cached;
    return backend.readKv('$snapPrefix$token');
  }

  // ---- ページの画像 ----

  /// 白紙・罫線などのページを作る(画像は `<ページid>-bg` のキーで置く。同じ id なら同じキー)。
  Future<StudyPage> makePage(String pageId, NotebookPageTemplate template,
      {double width = 1600, double height = 2100}) async {
    final maker = _pageMaker;
    if (maker != null) return maker(pageId, template, width, height);
    final bytes = await ImportService()
        .notebookPageBytes(template, width: width, height: height);
    final key = '$pageId-bg';
    await repo.saveImageWithKey(key, bytes);
    final w = width.round().clamp(320, 4096).toDouble();
    final h = height.round().clamp(320, 4096).toDouble();
    return StudyPage(id: pageId, imageKey: key, imageWidth: w, imageHeight: h)
      ..backgroundTemplateStyle = template.style.name
      ..backgroundSpacingMm = template.spacingMm;
  }

  /// テンプレートの画像だけ作る(既存ページの背景の差し替え用)。キーを返す。
  Future<String> makeBackgroundImage(String key, NotebookPageTemplate template,
      {required double width, required double height}) async {
    if (_pageMaker != null) {
      final p = await _pageMaker(key, template, width, height);
      return p.imageKey;
    }
    final bytes = await ImportService()
        .notebookPageBytes(template, width: width, height: height);
    await repo.saveImageWithKey(key, bytes);
    return key;
  }
}
