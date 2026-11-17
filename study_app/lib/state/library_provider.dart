import 'dart:async';
import 'dart:convert';

import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';

import '../data/folder_store.dart';
import '../data/image_sync.dart';
import '../data/import_service.dart' show PdfImportInfo;
import '../data/repository.dart';
import '../models/models.dart';

class LibraryProvider extends ChangeNotifier {
  LibraryProvider(this._repo) {
    _start();
  }

  final StudyRepository _repo;

  StreamSubscription<List<StudyDocument>>? _docsSub;
  StreamSubscription<List<GroupQuizBatch>>? _groupQuizzesSub;

  /// ゴミ箱に入っていないノート(ほとんどの画面はこちらを使う)。
  List<StudyDocument> documents = [];

  /// ゴミ箱のノート(入れたのが新しい順)。
  List<StudyDocument> trash = [];

  /// ゴミ箱に入れてから、完全に消すまでの日数。
  static const trashDays = 30;
  List<GroupQuizBatch> groupQuizBatches = [];
  bool loading = true;

  /// 通知のたびに増える番号。ノートやフォルダが変わったかを、画面側が
  /// 「この番号が前と同じなら、前の集計をそのまま使う」と判断するのに使う。
  int revision = 0;

  @override
  void notifyListeners() {
    revision++;
    super.notifyListeners();
  }

  void _start() {
    _docsSub?.cancel();
    _groupQuizzesSub?.cancel();
    loading = true;
    notifyListeners();
    _docsSub = _repo.watchAll().listen((docs) {
      documents = [
        for (final d in docs)
          if (!d.trashed) d
      ];
      trash = [
        for (final d in docs)
          if (d.trashed) d
      ]..sort((a, b) => b.trashedAt!.compareTo(a.trashedAt!));
      loading = false;
      notifyListeners();
      unawaited(_purgeOldTrash());
    });
    _groupQuizzesSub = _repo.watchGroupQuizzes().listen((batches) {
      groupQuizBatches = batches;
      notifyListeners();
    });
  }

  /// 連携コードを変更した後に呼ぶ。新しいIDのクラウドデータを購読し直す。
  void reload() => _start();

  /// 取り込みで同時に処理するページ数(多いほど速いが、メモリを食う)。
  static const importConcurrency = 3;

  /// [images] からノートを作る。1ページずつ(最大 [importConcurrency] 並列)、
  /// 画像の大きさをヘッダーだけ読んで保存するので、数百ページのPDFでもメモリは増え続けない。
  ///
  /// [releaseImages] が true なら、保存し終えたページのバイト列は [images] から外す
  /// (呼び出し側がそのあと [images] を使わないときだけ)。
  /// [cancelled] が true を返したら、そこまでの保存を捨てて null を返す(途中のノートは残さない)。
  Future<StudyDocument?> createDocument({
    required String title,
    required String subject,
    required List<Uint8List> images,
    String group = '',
    bool syncEnabled = true,
    bool releaseImages = false,
    bool Function()? cancelled,
    void Function(int done, int total)? onProgress,
  }) async {
    if (images.isEmpty) return null;
    // PDFの文字の層は、ページの束(先頭のバイト列)で見分けるので、先に受け取る。
    final pdf = PdfImportInfo.takeFor(images);
    final total = images.length;
    final pages = List<StudyPage?>.filled(total, null);
    final savedKeys = <String>[];
    var next = 0;
    var done = 0;
    var stopped = false;
    Object? failure;

    Future<void> worker() async {
      while (!stopped) {
        if (cancelled?.call() ?? false) {
          stopped = true;
          return;
        }
        final i = next++;
        if (i >= total) return;
        try {
          final bytes = images[i];
          // ローカルには取り込み時点のバイト列をそのまま残し、その寸法で
          // 注釈座標を一貫させる(クラウドへも同じバイト列を送る)。
          var size = await imageSizeOf(bytes);
          if (size == null) {
            final img = await decodeUiImage(bytes);
            size = Size(img.width.toDouble(), img.height.toDouble());
            img.dispose();
          }
          final key = await _repo.saveImage(bytes, sync: syncEnabled);
          savedKeys.add(key);
          pages[i] = StudyPage(
            id: newId(),
            imageKey: key,
            imageWidth: size.width,
            imageHeight: size.height,
          );
          if (releaseImages) {
            try {
              images[i] = Uint8List(0);
            } catch (_) {
              // 変更できない一覧なら、そのまま。
            }
          }
          done++;
          onProgress?.call(done, total);
        } catch (e) {
          failure ??= e;
          stopped = true;
        }
      }
    }

    await Future.wait([
      for (var w = 0; w < importConcurrency && w < total; w++) worker(),
    ]);
    if (failure != null || (cancelled?.call() ?? false) || stopped) {
      // 途中でやめた・失敗した: 保存済みの画像を消し、ノートは作らない。
      for (final key in savedKeys) {
        try {
          await _repo.deleteImage(key);
        } catch (_) {}
      }
      if (failure != null) throw failure!;
      return null;
    }
    final built = [for (final p in pages) p!];
    final now = DateTime.now();
    // PDFなら、文字の層を各ページに入れ、しおりをそのまま目次にする。
    pdf?.applyTo(built);
    final pdfToc = pdf?.tocEntries(built) ?? const <TocEntry>[];
    final doc = StudyDocument(
      id: newId(),
      title: title,
      subject: subject,
      group: group,
      syncEnabled: syncEnabled,
      createdAt: now,
      updatedAt: now,
      pages: built,
      toc: pdfToc,
      tocMeta: pdfToc.isEmpty ? null : pdf!.tocMeta(built),
    );
    await _repo.save(doc);
    return doc;
  }

  /// 同じ題名のノートが無い名前にする(「ノート 11/17」「ノート 11/17 (2)」…)。ゴミ箱の中も数える。
  String uniqueTitle(String base) {
    final used = {
      for (final d in [...documents, ...trash]) d.title,
    };
    if (!used.contains(base)) return base;
    for (var n = 2;; n++) {
      final candidate = '$base ($n)';
      if (!used.contains(candidate)) return candidate;
    }
  }

  /// 他の端末の書き込みを消さないよう、最新を読み直して [edit] を当てて保存する。
  /// 画面に出ている [doc] にも同じ変更を先に当てる(すぐ見た目に出す)。
  /// [touch] が false なら更新日時は動かさない(中身を変えない操作用)。
  Future<void> _edit(StudyDocument doc, void Function(StudyDocument d) edit,
      {bool touch = false}) async {
    edit(doc);
    await _repo.editDocument(doc.id, edit, touch: touch);
  }

  Future<void> rename(StudyDocument doc,
      {required String title, required String subject, String? group}) =>
      _edit(doc, (d) {
        d.title = title;
        d.subject = subject;
        if (group != null) d.group = group;
      });

  /// ノートを複製する(画像も別のキーにコピーするので、元を消しても残る)。
  /// 名前は「◯◯のコピー」、同じフォルダに入る。
  Future<StudyDocument?> duplicate(StudyDocument doc) async {
    var json = jsonEncode(doc.toJson());
    for (final key in referencedImageKeys(doc).toSet()) {
      final bytes = await _repo.ensureImageBytes(key);
      if (bytes == null) continue;
      final newKey = await _repo.saveImage(bytes, sync: doc.syncEnabled);
      json = json.replaceAll('"$key"', '"$newKey"');
    }
    final map = jsonDecode(json) as Map<String, dynamic>;
    map['id'] = newId();
    map['title'] = '${doc.title}のコピー';
    map.remove('trashed');
    final now = DateTime.now().toIso8601String();
    map['created'] = now;
    map['updated'] = now;
    final copy = StudyDocument.fromJson(map);
    await _repo.save(copy);
    return copy;
  }

  /// ゴミ箱へ入れる(他の端末でもゴミ箱に入る)。
  Future<void> moveToTrash(StudyDocument doc) async {
    final at = DateTime.now();
    doc.trashedAt = at;
    documents.remove(doc);
    trash.insert(0, doc);
    notifyListeners();
    await _repo.editDocument(doc.id, (d) => d.trashedAt = at, touch: false);
  }

  /// ゴミ箱から元に戻す。
  Future<void> restore(StudyDocument doc) async {
    doc.trashedAt = null;
    trash.remove(doc);
    if (!documents.contains(doc)) documents.insert(0, doc);
    notifyListeners();
    await _repo.editDocument(doc.id, (d) => d.trashedAt = null, touch: false);
  }

  /// ゴミ箱を空にする(元に戻せない)。
  Future<void> emptyTrash() async {
    for (final doc in [...trash]) {
      await delete(doc);
    }
  }

  bool _purging = false;

  Future<void> _purgeOldTrash() async {
    if (_purging) return;
    _purging = true;
    try {
      final limit = DateTime.now().subtract(const Duration(days: trashDays));
      for (final doc in [...trash]) {
        if (doc.trashedAt!.isBefore(limit)) await delete(doc);
      }
    } finally {
      _purging = false;
    }
  }

  /// ノートをフォルダへ移す(''ならどのフォルダにも入れない)。
  Future<void> moveToFolder(StudyDocument doc, String folder) async {
    if (doc.group == folder) return;
    await _edit(doc, (d) => d.group = folder);
    notifyListeners();
  }

  /// ノートの所属フォルダを、id → フォルダ の対応どおりに戻す(中身は触らない)。
  Future<void> _restoreGroups(Map<String, String> groups) async {
    for (final e in groups.entries) {
      await _repo.editDocument(e.key, (d) => d.group = e.value, touch: false);
      for (final d in documents) {
        if (d.id == e.key) d.group = e.value;
      }
    }
    notifyListeners();
  }

  /// 同じ名前のフォルダが既にあるとき「名前 2」にした、使える道筋。
  String uniqueFolderPath(String wanted, {String? ignoring}) {
    final all = {
      for (final f in FolderStore.instance.allFolders(documents))
        if (ignoring == null || !FolderStore.isWithin(f, ignoring)) f,
    };
    return FolderStore.uniquePath(wanted, all);
  }

  /// フォルダの名前を変える・別のフォルダの中へ移す(中のノートも一緒に)。
  /// 行き先に同じ名前のフォルダがあるときは、混ぜずに「名前 2」にする。
  /// 実際の行き先と、ぴったり元に戻す関数を返す(動かせなければ行き先は [from])。
  Future<({String to, Future<void> Function() undo})> moveFolder(
      String from, String to) async {
    if (from == to || FolderStore.isWithin(to, from)) {
      return (to: from, undo: () async {});
    }
    final actual = uniqueFolderPath(to);
    final folderBefore = FolderStore.instance.snapshot();
    final groupsBefore = {
      for (final d in documents)
        if (FolderStore.isWithin(d.group, from)) d.id: d.group,
    };
    FolderStore.instance.rename(from, actual);
    for (final doc in [...documents]) {
      if (FolderStore.isWithin(doc.group, from)) {
        final target = FolderStore.moved(doc.group, from, actual);
        await _edit(doc, (d) => d.group = target);
      }
    }
    notifyListeners();
    return (
      to: actual,
      undo: () async {
        FolderStore.instance.restoreSnapshot(folderBefore);
        await _restoreGroups(groupsBefore);
      },
    );
  }

  /// フォルダを消す。中のノートとフォルダは、消したフォルダの親へ出す
  /// (親に同じ名前があれば「名前 2」)。ぴったり元に戻す関数を返す。
  Future<({String parent, Future<void> Function() undo})> deleteFolder(
      String path) async {
    final parent = FolderStore.parentOf(path);
    final folderBefore = FolderStore.instance.snapshot();
    final groupsBefore = {
      for (final d in documents)
        if (FolderStore.isWithin(d.group, path)) d.id: d.group,
    };
    final children = FolderStore.instance.childrenOf(path, documents);
    // 下のフォルダ(色・お気に入りごと)を親へ移してから、空になったフォルダを消す。
    final used = {
      for (final f in FolderStore.instance.allFolders(documents))
        if (!FolderStore.isWithin(f, path)) f,
    };
    final newPaths = <String, String>{};
    for (final child in children) {
      final target = FolderStore.uniquePath(
          FolderStore.join(parent, FolderStore.nameOf(child)), used);
      used.add(target);
      newPaths[child] = target;
      FolderStore.instance.rename(child, target);
    }
    FolderStore.instance.remove(path);
    for (final doc in [...documents]) {
      if (!FolderStore.isWithin(doc.group, path)) continue;
      var target = parent;
      for (final e in newPaths.entries) {
        if (FolderStore.isWithin(doc.group, e.key)) {
          target = FolderStore.moved(doc.group, e.key, e.value);
          break;
        }
      }
      await _edit(doc, (d) => d.group = target);
    }
    notifyListeners();
    return (
      parent: parent,
      undo: () async {
        FolderStore.instance.restoreSnapshot(folderBefore);
        await _restoreGroups(groupsBefore);
      },
    );
  }

  /// 既存のグループ名一覧(最近更新されたドキュメント順、重複なし)。
  List<String> get groupNames {
    final seen = <String>{};
    final result = <String>[];
    for (final d in documents) {
      if (d.group.isNotEmpty && seen.add(d.group)) result.add(d.group);
    }
    return result;
  }

  Future<void> delete(StudyDocument doc) async {
    await _repo.deleteDocument(doc);
  }

  /// プリント単位でクラウド同期のON/OFFを切り替える。
  Future<void> setSyncEnabled(StudyDocument doc, bool enabled) async {
    await _repo.setDocumentSync(doc, enabled);
    notifyListeners();
  }

  /// お気に入りに入れる/外す(他の端末にも同期される)。
  Future<void> setFavorite(StudyDocument doc, bool favorite) async {
    if (doc.favorite == favorite) return;
    doc.favorite = favorite;
    notifyListeners();
    await _repo.editDocument(doc.id, (d) => d.favorite = favorite,
        touch: false);
  }

  /// お気に入りのノート(ゴミ箱以外)。
  List<StudyDocument> get favorites => [
        for (final d in documents)
          if (d.favorite) d
      ];

  Future<void> addGroupQuizBatch(GroupQuizBatch batch) async {
    await _repo.saveGroupQuizBatch(batch);
  }

  Future<void> deleteGroupQuizBatch(GroupQuizBatch batch) async {
    await _repo.deleteGroupQuizBatch(batch);
  }

  @override
  void dispose() {
    _docsSub?.cancel();
    _groupQuizzesSub?.cancel();
    super.dispose();
  }
}
