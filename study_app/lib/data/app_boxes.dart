import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'app_windows.dart';

/// 保存データ(Hiveのbox)を開く入口。
///
/// ホスト(ふつうは唯一のウィンドウ)では、そのままHiveのboxを返す。
/// iPadで2つ目以降のウィンドウでは、ホストの中身を写した[MirrorBox]を返し、
/// 書き込みはホストに頼む。同じファイルを2か所から書いて壊さないため。
class AppBoxes {
  AppBoxes._();

  /// 画像のように大きなboxは、写しを丸ごと持たず、使うときに取りに行く。
  ///
  /// `note_versions` は履歴バージョン(ノート全体のJSONを最大20個ぶん持つので数百MBになりうる)。
  /// 普通のboxだと最初に開くとき全部をメモリに読んで画面が固まるため、キーだけ持つ LazyBox で開く。
  static const _lazyBoxes = {'images', 'note_versions'};

  static final Map<String, MirrorBox> _mirrors = {};
  static final Map<String, Future<MirrorBox>> _mirrorOpening = {};
  static final Set<String> _watched = {};

  /// 変更を頼んだウィンドウ(boxとキーごとに、届いた順)。
  static final Map<String, Queue<int>> _origins = {};

  static final _external = StreamController<(String, Object?)>.broadcast();

  /// ほかのウィンドウが書き換えた(box, キー)。開いているノートの読み直しに使う。
  static Stream<(String, Object?)> get externalChanges => _external.stream;

  /// ほかのウィンドウが[box]の値を書き換えたら[onChange]を呼ぶ(キーは文字列)。
  /// 手元に読み込んで持っている値(カードの覚え具合・予定のチェックなど)を
  /// 読み直し、どのウィンドウでも同じ内容を出すために使う。
  static StreamSubscription<void> watchExternal(
          String box, void Function(String key) onChange) =>
      _external.stream
          .where((c) => c.$1 == box)
          .listen((c) => onChange('${c.$2}'));

  /// ホストが、ほかのウィンドウから受ける依頼(boxの読み書き以外)。
  static final Map<String, Future<Object?> Function(Map<dynamic, dynamic> args)>
      hostOps = {};

  static bool get _mirror => !AppWindows.isHost;

  /// ほかのウィンドウとのやり取りを始める(mainで最初に1回)。
  static void start() {
    if (_mirror) {
      AppWindows.changeHandler = _applyChange;
    } else {
      AppWindows.hostHandler = _handleRequest;
    }
  }

  static Future<Box<dynamic>> open(String name) async {
    if (_mirror) {
      final existing = _mirrors[name];
      if (existing != null) return existing;
      return _mirrorOpening[name] ??= MirrorBox._open(
        name,
        lazy: _lazyBoxes.contains(name),
      ).then((box) {
        _mirrors[name] = box;
        return box;
      });
    }
    final box = await Hive.openBox<dynamic>(name);
    _watchForWindows(box);
    return box;
  }

  /// 中身を持たずに(キーだけ持って)開く。値は[readValue]で1つずつ読む。
  /// ホスト以外のウィンドウでは、[_lazyBoxes]にあるboxの写しを返す(値は使うときに取りに行く)。
  static Future<BoxBase<dynamic>> openLazy(String name) async {
    if (_mirror) return open(name);
    final box = await Hive.openLazyBox<dynamic>(name);
    _watchForWindows(box);
    return box;
  }

  /// [openLazy]で開いたboxから、値を1つ読む(普通のboxでも使える)。
  static Future<dynamic> readValue(BoxBase<dynamic> box, dynamic key) async {
    if (box is MirrorBox) return box.ensure(key);
    if (box is LazyBox<dynamic>) return box.get(key);
    return (box as Box<dynamic>).get(key);
  }

  static bool isOpen(String name) =>
      _mirror ? _mirrors.containsKey(name) : Hive.isBoxOpen(name);

  static Box<dynamic> box(String name) =>
      _mirror ? _mirrors[name]! : Hive.box<dynamic>(name);

  /// 開いていればそのbox、まだならnull。
  static Box<dynamic>? maybe(String name) => isOpen(name) ? box(name) : null;

  // ---- ホスト ----

  static void _watchForWindows(BoxBase<dynamic> box) {
    if (!AppWindows.supported || !_watched.add(box.name)) return;
    final lazy = _lazyBoxes.contains(box.name);
    box.watch().listen((event) {
      final origin = _origins['${box.name}\u0000${event.key}'];
      final from = origin == null || origin.isEmpty ? 0 : origin.removeFirst();
      AppWindows.broadcast({
        'box': box.name,
        'key': event.key,
        'deleted': event.deleted,
        if (!lazy && !event.deleted) 'value': event.value,
        'origin': from,
      });
    });
  }

  static Future<Object?> _handleRequest(int from, Object? request) async {
    if (request is! Map) return null;
    final op = request['op'] as String? ?? '';
    final name = request['box'] as String?;
    if (name == null) {
      final handler = hostOps[op];
      if (handler == null) throw StateError('unknown window op: $op');
      return handler(request);
    }
    final lazy = _lazyBoxes.contains(name);
    final BoxBase<dynamic> box =
        lazy && name != 'images' ? await openLazy(name) : await open(name);
    final key = request['key'];
    switch (op) {
      case 'open':
        return {
          'keys': box.keys.toList(),
          if (!lazy) 'values': (box as Box<dynamic>).toMap(),
        };
      case 'get':
        return {'value': await readValue(box, key)};
      case 'put':
        _remember(name, key, from);
        await box.put(key, request['value']);
        _external.add((name, key));
        return null;
      case 'delete':
        if (!box.containsKey(key)) return null;
        _remember(name, key, from);
        await box.delete(key);
        _external.add((name, key));
        return null;
    }
    throw StateError('unknown box op: $op');
  }

  static void _remember(String box, Object? key, int from) {
    if (!_watched.contains(box)) return;
    (_origins['$box\u0000$key'] ??= Queue<int>()).add(from);
  }

  // ---- ホスト以外 ----

  static void _applyChange(Object? change) {
    if (change is! Map) return;
    final name = change['box'] as String?;
    if (name == null) {
      _otherChange?.call(change);
      return;
    }
    if (change['origin'] == AppWindows.windowId) return;
    final box = _mirrors[name];
    if (box == null) return;
    box._applyRemote(change['key'], change['value'],
        deleted: change['deleted'] == true,
        hasValue: change.containsKey('value'));
    _external.add((name, change['key']));
  }

  static void Function(Map<dynamic, dynamic> change)? _otherChange;

  /// box以外の知らせ(同期で届いたkvなど)の受け取り口。
  static set onOtherChange(void Function(Map<dynamic, dynamic> change) f) =>
      _otherChange = f;

  /// ホストに頼む(box以外の操作)。
  static Future<Object?> askHost(String op, [Map<String, Object?>? args]) =>
      AppWindows.toHost({'op': op, ...?args});

  @visibleForTesting
  static void resetForTest() {
    _mirrors.clear();
    _mirrorOpening.clear();
    _watched.clear();
    _origins.clear();
    hostOps.clear();
  }
}

/// ホストのboxの写し。読むのは手元、書くのはホスト経由。
///
/// [lazy]なboxは中身を持たず、[ensure]で必要な値だけ取りに行く。
class MirrorBox implements Box<dynamic> {
  MirrorBox._(this.name, {required this.lazy});

  @override
  final String name;

  @override
  final bool lazy;

  final Map<dynamic, dynamic> _data = {};
  final Set<dynamic> _keys = {};
  final _events = StreamController<BoxEvent>.broadcast();
  Future<void> _writeTail = Future.value();

  static Future<MirrorBox> _open(String name, {required bool lazy}) async {
    final box = MirrorBox._(name, lazy: lazy);
    final reply =
        await AppWindows.toHost({'op': 'open', 'box': name}) as Map? ?? {};
    box._keys.addAll(reply['keys'] as List? ?? const []);
    final values = reply['values'];
    if (values is Map) box._data.addAll(values);
    return box;
  }

  /// [lazy]なboxで、まだ手元にない値をホストから取ってくる。
  Future<dynamic> ensure(dynamic key) async {
    if (_data.containsKey(key) || !_keys.contains(key)) return _data[key];
    final reply =
        await AppWindows.toHost({'op': 'get', 'box': name, 'key': key}) as Map?;
    final value = reply?['value'];
    if (value != null) _data[key] = value;
    return value;
  }

  void _applyRemote(dynamic key, dynamic value,
      {required bool deleted, required bool hasValue}) {
    if (deleted) {
      _keys.remove(key);
      _data.remove(key);
    } else {
      _keys.add(key);
      if (hasValue) {
        _data[key] = value;
      } else {
        // 大きな値は、次に使うときに取り直す。
        _data.remove(key);
      }
    }
    _events.add(BoxEvent(key, hasValue ? value : null, deleted));
  }

  Future<void> _send(Map<String, Object?> request) {
    final result = _writeTail.then((_) => AppWindows.toHost(request));
    _writeTail = result.then((_) {}, onError: (Object error) {
      debugPrint('Window write failed ($name): $error');
    });
    return result.then((_) {});
  }

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      _data.containsKey(key) ? _data[key] : defaultValue;

  @override
  Future<void> put(dynamic key, dynamic value) {
    _keys.add(key);
    _data[key] = value;
    _events.add(BoxEvent(key, value, false));
    return _send({'op': 'put', 'box': name, 'key': key, 'value': value});
  }

  @override
  Future<void> putAll(Map<dynamic, dynamic> entries) async {
    for (final e in entries.entries) {
      await put(e.key, e.value);
    }
  }

  @override
  Future<void> delete(dynamic key) {
    _keys.remove(key);
    _data.remove(key);
    _events.add(BoxEvent(key, null, true));
    return _send({'op': 'delete', 'box': name, 'key': key});
  }

  @override
  Future<void> deleteAll(Iterable<dynamic> keys) async {
    for (final key in keys.toList()) {
      await delete(key);
    }
  }

  @override
  Iterable<dynamic> get keys => lazy ? _keys : _data.keys;

  @override
  Iterable<dynamic> get values => _data.values;

  @override
  Map<dynamic, dynamic> toMap() => Map.of(_data);

  @override
  bool containsKey(dynamic key) =>
      lazy ? _keys.contains(key) : _data.containsKey(key);

  @override
  int get length => keys.length;

  @override
  bool get isEmpty => keys.isEmpty;

  @override
  bool get isNotEmpty => keys.isNotEmpty;

  @override
  bool get isOpen => true;

  @override
  String? get path => null;

  @override
  Stream<BoxEvent> watch({dynamic key}) =>
      key == null ? _events.stream : _events.stream.where((e) => e.key == key);

  @override
  Future<void> flush() => _writeTail;

  @override
  Future<void> compact() async {}

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
      'MirrorBox($name) does not support ${invocation.memberName}');
}
