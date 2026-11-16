import 'dart:async';
import 'dart:convert';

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

  Future<StudyDocument?> createDocument({
    required String title,
    required String subject,
    required List<Uint8List> images,
    String group = '',
    bool syncEnabled = true,
  }) async {
    if (images.isEmpty) return null;
    // 複数ページ(スキャン等)でも並列に保存し、体感速度を上げる。
    // ローカルには取り込み時点のバイト列をそのまま残し、その寸法で
    // 注釈座標を一貫させる。クラウドへのアップロードもrepository側で
    // 同じバイト列を使う(元画質のまま同期する)。
    final pages = await Future.wait(images.map((bytes) async {
      final img = await decodeUiImage(bytes);
      final key = await _repo.saveImage(bytes, sync: syncEnabled);
      final page = StudyPage(
        id: newId(),
        imageKey: key,
        imageWidth: img.width.toDouble(),
        imageHeight: img.height.toDouble(),
      );
      img.dispose();
      return page;
    }));
    final now = DateTime.now();
    // PDFなら、文字の層を各ページに入れ、しおりをそのまま目次にする。
    final pdf = PdfImportInfo.takeFor(images);
    pdf?.applyTo(pages);
    final pdfToc = pdf?.tocEntries(pages) ?? const <TocEntry>[];
    final doc = StudyDocument(
      id: newId(),
      title: title,
      subject: subject,
      group: group,
      syncEnabled: syncEnabled,
      createdAt: now,
      updatedAt: now,
      pages: pages,
      toc: pdfToc,
      tocMeta: pdfToc.isEmpty ? null : pdf!.tocMeta(pages),
    );
    await _repo.save(doc);
    return doc;
  }

  Future<void> rename(StudyDocument doc,
      {required String title, required String subject, String? group}) async {
    doc.title = title;
    doc.subject = subject;
    if (group != null) doc.group = group;
    await _repo.save(doc);
  }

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
    doc.trashedAt = DateTime.now();
    documents.remove(doc);
    trash.insert(0, doc);
    notifyListeners();
    await _repo.save(doc);
  }

  /// ゴミ箱から元に戻す。
  Future<void> restore(StudyDocument doc) async {
    doc.trashedAt = null;
    trash.remove(doc);
    if (!documents.contains(doc)) documents.insert(0, doc);
    notifyListeners();
    await _repo.save(doc);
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
    doc.group = folder;
    await _repo.save(doc);
    notifyListeners();
  }

  /// フォルダの名前を変える・別のフォルダの中へ移す(中のノートも一緒に)。
  Future<void> moveFolder(String from, String to) async {
    if (from == to || FolderStore.isWithin(to, from)) return;
    FolderStore.instance.rename(from, to);
    for (final doc in [...documents]) {
      if (FolderStore.isWithin(doc.group, from)) {
        doc.group = FolderStore.moved(doc.group, from, to);
        await _repo.save(doc);
      }
    }
    notifyListeners();
  }

  /// フォルダを消す。中のノートは、消したフォルダの親へ出す。
  Future<void> removeFolder(String path) async {
    final parent = FolderStore.parentOf(path);
    FolderStore.instance.remove(path);
    for (final doc in [...documents]) {
      if (FolderStore.isWithin(doc.group, path)) {
        doc.group = parent;
        await _repo.save(doc);
      }
    }
    notifyListeners();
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
    await _repo.save(doc);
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
