import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../models/models.dart';
import 'home_sync_engine.dart';
import 'app_boxes.dart';

/// ライブラリのフォルダ。
///
/// ノートのフォルダは、ノートの `group` に「英語/単語」のような道筋で持つ
/// (以前のグループと同じ欄なので、ノートと一緒に同期され、グループのAI問題も使える)。
/// ノートの無いフォルダや色は、ここに保存して kv `library:folders` で同期する。
class FolderStore extends ChangeNotifier {
  FolderStore._();

  static final instance = FolderStore._();

  static const separator = '/';
  static const _key = 'libraryFolders';
  static const _editedKey = 'libraryFoldersEdited';
  static const _kvKey = 'library:folders';
  static const _favKey = 'libraryFolderFavorites';

  /// フォルダの色の候補(0なら色なし)。
  static const colors = [
    0,
    0xFF2F7CF6,
    0xFF34C759,
    0xFFFF9500,
    0xFFFF3B30,
    0xFFAF52DE,
    0xFFFF2D55,
    0xFF5AC8FA,
    0xFF8E8E93,
  ];

  /// 道筋 → 色(0は色なし)。
  Map<String, int> _folders = {};

  /// お気に入りのフォルダの道筋(ライブラリの「お気に入り」に出す)。
  Set<String> _favorites = {};
  HomeSyncEngine? _engine;

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  StreamSubscription<void>? _external;

  /// ほかのウィンドウで変えたフォルダを読み直す。
  void watchWindows() {
    _external ??= AppBoxes.watchExternal('settings', (key) {
      if (key == _key) load();
    });
  }

  void load() {
    final raw = _box?.get(_key);
    _folders = raw is Map
        ? {
            for (final e in raw.entries)
              if (e.key is String && (e.key as String).isNotEmpty)
                e.key as String: e.value is int ? e.value as int : 0,
          }
        : {};
    final favs = _box?.get(_favKey);
    _favorites = favs is List ? {for (final f in favs) if (f is String) f} : {};
    notifyListeners();
  }

  /// 家のサーバー経由で、フォルダ(空のフォルダ・色)を他の端末と合わせる。
  void attach(HomeSyncEngine engine) {
    if (!engine.enabled || _engine != null) return;
    _engine = engine;
    engine.onKv('library:', (id, value, record) async {
      if (id != 'folders' || value == null) return;
      final edited = (record['edited'] as num?)?.toInt() ?? 0;
      final localEdited = _box?.get(_editedKey) as int? ?? 0;
      if (edited < localEdited) return;
      final folders = value['folders'];
      if (folders is! Map) return;
      _folders = {
        for (final e in folders.entries)
          if (e.key is String && (e.key as String).isNotEmpty)
            e.key as String: e.value is int ? e.value as int : 0,
      };
      final favs = value['favorites'];
      if (favs is List) {
        _favorites = {for (final f in favs) if (f is String) f};
        await _box?.put(_favKey, _favorites.toList());
      }
      await _box?.put(_key, _folders);
      await _box?.put(_editedKey, edited);
      notifyListeners();
    });
  }

  void _save() {
    final edited = DateTime.now().millisecondsSinceEpoch;
    unawaited(_box?.put(_key, Map<String, int>.of(_folders)));
    unawaited(_box?.put(_favKey, _favorites.toList()));
    unawaited(_box?.put(_editedKey, edited));
    unawaited(_engine?.putKv(_kvKey, {
      'folders': Map<String, int>.of(_folders),
      'favorites': _favorites.toList(),
    }));
    notifyListeners();
  }

  // ---- 道筋の扱い ----

  static String parentOf(String path) {
    final i = path.lastIndexOf(separator);
    return i < 0 ? '' : path.substring(0, i);
  }

  static String nameOf(String path) =>
      path.substring(path.lastIndexOf(separator) + 1);

  static String join(String parent, String name) =>
      parent.isEmpty ? name : '$parent$separator$name';

  /// pathの中(pathそのもの、またはその下のフォルダ)にあるか。
  static bool isWithin(String path, String folder) =>
      folder.isEmpty || path == folder || path.startsWith('$folder$separator');

  /// フォルダ名に使えない文字を除く。
  static String cleanName(String name) =>
      name.replaceAll(separator, '・').trim();

  /// 保存したフォルダと、ノートが入っているフォルダ(とその親)のすべて。
  Set<String> allFolders(Iterable<StudyDocument> docs) {
    final out = <String>{};
    void addWithParents(String path) {
      var p = path;
      while (p.isNotEmpty && out.add(p)) {
        p = parentOf(p);
      }
    }

    _folders.keys.forEach(addWithParents);
    for (final d in docs) {
      addWithParents(d.group);
    }
    return out;
  }

  /// [parent] の直下のフォルダ(名前順)。
  List<String> childrenOf(String parent, Iterable<StudyDocument> docs) {
    final list = [
      for (final f in allFolders(docs))
        if (parentOf(f) == parent) f,
    ]..sort((a, b) => nameOf(a).compareTo(nameOf(b)));
    return list;
  }

  int colorOf(String path) => _folders[path] ?? 0;

  bool isFavorite(String path) => _favorites.contains(path);

  /// お気に入りのフォルダ(道筋の順)。
  List<String> get favoritePaths => _favorites.toList()..sort();

  void setFavorite(String path, bool favorite) {
    if (favorite == _favorites.contains(path)) return;
    favorite ? _favorites.add(path) : _favorites.remove(path);
    _save();
  }

  /// [path]とその下の、お気に入りの印。秘書の操作の控え用。
  Set<String> favoritesWithin(String path) =>
      {for (final f in _favorites) if (isWithin(f, path)) f};

  /// [path]とその下のお気に入りの印を、[favorites]の内容に入れ替える(秘書の「元に戻す」用)。
  void replaceFavorites(String path, Set<String> favorites) {
    _favorites.removeWhere((f) => isWithin(f, path));
    _favorites.addAll(favorites);
    _save();
  }

  /// 保存してあるフォルダ([path] とその下)の 道筋 → 色。秘書の操作の控え用。
  Map<String, int> treeOf(String path) => {
        for (final e in _folders.entries)
          if (isWithin(e.key, path)) e.key: e.value,
      };

  /// [path] とその下の保存を、[tree] の内容に入れ替える(秘書の「元に戻す」用)。
  void replaceTree(String path, Map<String, int> tree) {
    _folders.removeWhere((key, _) => isWithin(key, path));
    _folders.addAll(tree);
    _save();
  }

  /// 今のフォルダの状態(色とお気に入り)の控え。フォルダの移動・削除を、
  /// そっくり元に戻す([restoreSnapshot])ために使う。
  ({Map<String, int> folders, Set<String> favorites}) snapshot() =>
      (folders: Map<String, int>.of(_folders), favorites: Set<String>.of(_favorites));

  void restoreSnapshot(({Map<String, int> folders, Set<String> favorites}) s) {
    _folders = Map<String, int>.of(s.folders);
    _favorites = Set<String>.of(s.favorites);
    _save();
  }

  /// [folders] に無い、使われていない名前を返す。[wanted] が空いていればそれ、
  /// 埋まっていれば「名前 2」「名前 3」…(Files と同じ)。
  static String uniquePath(String wanted, Set<String> folders) {
    if (!folders.contains(wanted)) return wanted;
    for (var n = 2;; n++) {
      final candidate = '$wanted $n';
      if (!folders.contains(candidate)) return candidate;
    }
  }

  // ---- 変更 ----

  /// フォルダを作る。作った道筋を返す(同じ名前があればそれ)。
  String create(String parent, String name) {
    final path = join(parent, cleanName(name));
    _folders.putIfAbsent(path, () => 0);
    _save();
    return path;
  }

  void setColor(String path, int color) {
    _folders[path] = color;
    _save();
  }

  /// [from] を [to] に名前変更・移動したときの、ノートやフォルダの新しい道筋。
  static String moved(String path, String from, String to) =>
      path == from ? to : '$to${path.substring(from.length)}';

  /// フォルダの名前を変える(下のフォルダも一緒に)。ノートの移動は呼び出し側が
  /// [moved] を使って行う。
  void rename(String from, String to) {
    _folders = {
      for (final e in _folders.entries)
        isWithin(e.key, from) ? moved(e.key, from, to) : e.key: e.value,
    };
    _folders.putIfAbsent(to, () => 0);
    _favorites = {
      for (final f in _favorites) isWithin(f, from) ? moved(f, from, to) : f,
    };
    _save();
  }

  /// フォルダを消す(下のフォルダも)。中のノートは呼び出し側が親へ移す。
  void remove(String path) {
    _folders.removeWhere((key, _) => isWithin(key, path));
    _favorites.removeWhere((f) => isWithin(f, path));
    _save();
  }
}
