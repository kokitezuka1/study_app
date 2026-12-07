import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../models/models.dart';
import 'app_boxes.dart';

/// 保存した履歴バージョン1件。
class NoteVersion {
  NoteVersion({
    required this.id,
    required this.savedAt,
    required this.label,
    required this.pageCount,
    required this.json,
  });

  final String id;
  final DateTime savedAt;

  /// 「手動で保存」「自動保存」「復元前」など。
  final String label;
  final int pageCount;

  /// ノート全体(JSON文字列)。
  final String json;

  Map<String, Object> toMap() => {
        'id': id,
        'at': savedAt.millisecondsSinceEpoch,
        'label': label,
        'pages': pageCount,
        'json': json,
      };

  static NoteVersion? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final json = raw['json'];
    final at = raw['at'];
    if (json is! String || at is! int) return null;
    return NoteVersion(
      id: raw['id'] as String? ?? '$at',
      savedAt: DateTime.fromMillisecondsSinceEpoch(at),
      label: raw['label'] as String? ?? '',
      pageCount: raw['pages'] as int? ?? 0,
      json: json,
    );
  }

  /// このバージョンが使っているページ画像のキー。
  Set<String> get imageKeys => imageKeysOfNoteJson(
      jsonDecode(json) as Map<String, dynamic>);
}

/// ノートのJSON(Map)が使っているページ画像のキー。
Set<String> imageKeysOfNoteJson(Map<dynamic, dynamic> decoded) {
  final keys = <String>{};
  for (final page in decoded['pages'] as List? ?? const []) {
    if (page is! Map) continue;
    for (final key in ['img', 'originalImageKey']) {
      final value = page[key];
      if (value is String) keys.add(value);
    }
    for (final note in page['imageNotes'] as List? ?? const []) {
      if (note is Map && note['imageKey'] is String) {
        keys.add(note['imageKey'] as String);
      }
    }
  }
  return keys;
}

// 大きなJSONの文字列を、画面を止めないよう別のisolateで扱う。
String _encodeJson(Object? value) => jsonEncode(value);
List<String> _imageKeysOfJsonString(String json) =>
    imageKeysOfNoteJson(jsonDecode(json) as Map<dynamic, dynamic>).toList();


/// ノートの履歴バージョンを端末に保存する(同期はしない)。
///
/// 1つのバージョンはノート全体のJSONなので、大きなノートでは1つが数MB〜数十MBになる。
/// 以前は「ノート1冊 = 1つの値(最大20個のバージョンの一覧)」で持ち、普通のboxで開いていたため、
/// ノートを開いた最初の自動保存で
///  - box全体(全ノートの全バージョン)をメモリに読んで画面が数秒止まる
///  - 保存のたびに20個ぶんを書き直す
/// ことがあった。いまは、バージョンごとに 軽い記録(`m|ノート|id`)と本体(`v|ノート|id`)の
/// 2つの値に分け、LazyBox(キーだけ持つ)で開く。古い形式(キー=ノートのID、値=一覧)は
/// 読めて、最初の保存のときに新しい形式へ移す。
class VersionHistory {
  VersionHistory._();

  static const _boxName = 'note_versions';
  static const maxVersions = 20;
  static BoxBase<dynamic>? _box;

  @visibleForTesting
  static void resetForTest() => _box = null;

  static Future<BoxBase<dynamic>> _open() async =>
      _box ??= await AppBoxes.openLazy(_boxName);

  static String _metaKey(String docId, String id) => 'm|$docId|$id';
  static String _bodyKey(String docId, String id) => 'v|$docId|$id';

  /// このノートのバージョンの id(新しい形式のぶん)。
  static List<String> _ids(BoxBase<dynamic> box, String docId) {
    final prefix = 'm|$docId|';
    return [
      for (final key in box.keys)
        if (key is String && key.startsWith(prefix))
          key.substring(prefix.length),
    ];
  }

  static Future<List<NoteVersion>> _legacy(
      BoxBase<dynamic> box, String docId) async {
    if (!box.containsKey(docId)) return const [];
    final raw = await AppBoxes.readValue(box, docId);
    return raw is List
        ? raw.map(NoteVersion.fromMap).whereType<NoteVersion>().toList()
        : <NoteVersion>[];
  }

  static Future<List<NoteVersion>> list(String docId) async {
    final box = await _open();
    final versions = [...await _legacy(box, docId)];
    for (final id in _ids(box, docId)) {
      final meta = await AppBoxes.readValue(box, _metaKey(docId, id));
      final body = await AppBoxes.readValue(box, _bodyKey(docId, id));
      if (meta is! Map || body is! String) continue;
      final version = NoteVersion.fromMap({...meta, 'json': body});
      if (version != null) versions.add(version);
    }
    versions.sort((a, b) => b.savedAt.compareTo(a.savedAt));
    return versions;
  }

  /// 古い形式の一覧を、バージョンごとの値に移す(中身は変えない)。
  static Future<void> _migrateLegacy(
      BoxBase<dynamic> box, String docId) async {
    final legacy = await _legacy(box, docId);
    if (!box.containsKey(docId)) return;
    for (final version in legacy) {
      // 画像のキーは、大きなJSONを読み解く必要があるので、別のisolateで調べる。
      final imgs = await _imageKeysAsync(version.json);
      await _putVersion(box, docId, version, imgs);
    }
    await box.delete(docId);
  }

  static Future<List<String>> _imageKeysAsync(String json) async {
    try {
      return await compute(_imageKeysOfJsonString, json);
    } catch (_) {
      return const [];
    }
  }

  static Future<void> _putVersion(BoxBase<dynamic> box, String docId,
      NoteVersion version, Iterable<String> imgs) async {
    final map = version.toMap();
    final body = map.remove('json')! as String;
    await box.put(_bodyKey(docId, version.id), body);
    await box.put(_metaKey(docId, version.id), {...map, 'imgs': imgs.toList()});
  }

  static Future<NoteVersion> save(StudyDocument doc, String label) async {
    final box = await _open();
    await _migrateLegacy(box, doc.id);
    final now = DateTime.now();
    final tree = doc.toJson();
    // 大きなノートでは文字列にするだけで数百ミリ秒かかるので、別のisolateでする。
    String json;
    try {
      json = await compute(_encodeJson, tree);
    } catch (_) {
      json = jsonEncode(tree);
    }
    final version = NoteVersion(
      id: '${now.microsecondsSinceEpoch}',
      savedAt: now,
      label: label,
      pageCount: doc.pages.length,
      json: json,
    );
    await _putVersion(box, doc.id, version, imageKeysOfNoteJson(tree));
    // 古いものから消して、最大数に収める。
    final ids = _ids(box, doc.id);
    if (ids.length > maxVersions) {
      final times = <String, int>{};
      for (final id in ids) {
        final meta = await AppBoxes.readValue(box, _metaKey(doc.id, id));
        final at = meta is Map ? meta['at'] : null;
        times[id] = at is int ? at : 0;
      }
      ids.sort((a, b) => times[b]!.compareTo(times[a]!));
      for (final id in ids.skip(maxVersions)) {
        await box.delete(_metaKey(doc.id, id));
        await box.delete(_bodyKey(doc.id, id));
      }
    }
    return version;
  }

  static Future<void> delete(String docId, String versionId) async {
    final box = await _open();
    await box.delete(_metaKey(docId, versionId));
    await box.delete(_bodyKey(docId, versionId));
    // 古い形式の一覧に残っているものも消す。
    final legacy = await _legacy(box, docId);
    if (legacy.any((v) => v.id == versionId)) {
      final rest = [
        for (final v in legacy)
          if (v.id != versionId) v.toMap()
      ];
      if (rest.isEmpty) {
        await box.delete(docId);
      } else {
        await box.put(docId, rest);
      }
    }
  }

  /// 最後の保存の時刻(無ければ null)。大きな本体は読まない。
  static Future<DateTime?> lastSavedAt(String docId) async {
    final box = await _open();
    DateTime? latest;
    for (final id in _ids(box, docId)) {
      final meta = await AppBoxes.readValue(box, _metaKey(docId, id));
      final at = meta is Map ? meta['at'] : null;
      if (at is! int) continue;
      final t = DateTime.fromMillisecondsSinceEpoch(at);
      if (latest == null || t.isAfter(latest)) latest = t;
    }
    // 古い形式の一覧が残っているときだけ、そちらも見る(1回だけ。保存すると新しい形式に移る)。
    if (box.containsKey(docId)) {
      for (final v in await _legacy(box, docId)) {
        if (latest == null || v.savedAt.isAfter(latest)) latest = v.savedAt;
      }
    }
    return latest;
  }

  /// 最後の保存から1日以上たっていれば、自動で1つ保存する。
  static Future<void> autoSaveIfStale(StudyDocument doc) async {
    final last = await lastSavedAt(doc.id);
    if (last != null &&
        DateTime.now().difference(last) < const Duration(days: 1)) {
      return;
    }
    await save(doc, '自動保存');
  }

  /// どれかのバージョンが使っている画像なら、ページを消しても画像は残す。
  static Future<bool> usesImage(String docId, String key) async {
    final box = await _open();
    for (final id in _ids(box, docId)) {
      final meta = await AppBoxes.readValue(box, _metaKey(docId, id));
      final imgs = meta is Map ? meta['imgs'] : null;
      if (imgs is List && imgs.contains(key)) return true;
    }
    // 古い形式のぶんは、本体を読んで調べる。
    for (final version in await _legacy(box, docId)) {
      if ((await _imageKeysAsync(version.json)).contains(key)) return true;
    }
    return false;
  }
}
