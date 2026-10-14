import 'dart:convert';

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
  Set<String> get imageKeys {
    final decoded = jsonDecode(json) as Map<String, dynamic>;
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
}

/// ノートの履歴バージョンを端末に保存する(同期はしない)。
class VersionHistory {
  VersionHistory._();

  static const _boxName = 'note_versions';
  static const maxVersions = 20;
  static Box<dynamic>? _box;

  static Future<Box<dynamic>> _open() async =>
      _box ??= await AppBoxes.open(_boxName);

  static Future<List<NoteVersion>> list(String docId) async {
    final box = await _open();
    final raw = box.get(docId);
    final versions = raw is List
        ? raw.map(NoteVersion.fromMap).whereType<NoteVersion>().toList()
        : <NoteVersion>[];
    versions.sort((a, b) => b.savedAt.compareTo(a.savedAt));
    return versions;
  }

  static Future<NoteVersion> save(StudyDocument doc, String label) async {
    final box = await _open();
    final version = NoteVersion(
      id: '${DateTime.now().microsecondsSinceEpoch}',
      savedAt: DateTime.now(),
      label: label,
      pageCount: doc.pages.length,
      json: jsonEncode(doc.toJson()),
    );
    final versions = [version, ...await list(doc.id)];
    while (versions.length > maxVersions) {
      versions.removeLast();
    }
    await box.put(doc.id, [for (final v in versions) v.toMap()]);
    return version;
  }

  static Future<void> delete(String docId, String versionId) async {
    final box = await _open();
    final versions = await list(docId)
      ..removeWhere((v) => v.id == versionId);
    await box.put(docId, [for (final v in versions) v.toMap()]);
  }

  /// 最後の保存から1日以上たっていれば、自動で1つ保存する。
  static Future<void> autoSaveIfStale(StudyDocument doc) async {
    final versions = await list(doc.id);
    if (versions.isNotEmpty &&
        DateTime.now().difference(versions.first.savedAt) <
            const Duration(days: 1)) {
      return;
    }
    await save(doc, '自動保存');
  }

  /// どれかのバージョンが使っている画像なら、ページを消しても画像は残す。
  static Future<bool> usesImage(String docId, String key) async {
    if (!AppBoxes.isOpen(_boxName) && _box == null) return false;
    for (final version in await list(docId)) {
      if (version.imageKeys.contains(key)) return true;
    }
    return false;
  }
}
