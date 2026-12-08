import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';
import 'fsrs.dart';
import 'agenda_service.dart';
import 'sapuri_service.dart';
import 'brief_service.dart';
import 'flashcards.dart';
import 'folder_store.dart';
import 'quiz_progress.dart';
import 'recording_sync.dart';
import 'ref_book.dart';
import 'study_goals.dart';
import 'doc_crdt.dart';
import 'hlc.dart';
import 'home_sync_engine.dart';
import 'image_sync.dart';
import 'srs.dart';
import 'app_boxes.dart';
import 'class_questions.dart';
import 'secretary_actions.dart';
import 'secretary_service.dart';
import 'app_windows.dart';
import 'image_files.dart';
import 'auto_ocr.dart';
import 'note_prefetch.dart';
import 'power_saver.dart';
import 'background_blob_downloads.dart';

Future<ui.Image> decodeUiImage(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    final frame = await codec.getNextFrame();
    return frame.image;
  } finally {
    codec.dispose();
  }
}

/// 画像の縦横の大きさ(画素)。デコードせずにヘッダーから読む。読めなければ null。
Future<ui.Size?> imageSizeOf(Uint8List bytes) async {
  try {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final size =
        ui.Size(descriptor.width.toDouble(), descriptor.height.toDouble());
    descriptor.dispose();
    buffer.dispose();
    return size;
  } catch (_) {
    return null;
  }
}

/// ノートの保存と、自宅サーバーとのデバイス間同期。
/// ドキュメント(タイトル・ページ構成・手書き・付箋・正誤履歴)は
/// Hiveの`documents`ボックスにローカル永続化する(この端末での唯一の読み取り元)。
/// [StudyDocument.syncEnabled] なドキュメントだけ、[HomeSyncEngine] が
/// 自宅サーバーへ送り、他の端末の変更をローカルboxへ取り込む。
///
/// 画像本体はローカルではHiveの`images`ボックスへ保存し、自宅サーバーにも置く。
/// 以前Firebaseへ送った画像は、手元に無ければFirebaseから読んで自宅サーバーへ移す。
class StudyRepository implements HomeSyncLocal {
  StudyRepository() {
    homeSync = HomeSyncEngine(this);
  }

  /// 自宅サーバーとの同期(状態の表示や「今すぐ同期」に使う)。
  late final HomeSyncEngine homeSync;

  /// 秘書がアプリを操作する命令の口(ホストのウィンドウで、同期が始まったあとに付く)。
  SecretaryActions? secretaryActions;

  static const _groupQuizzesBoxName = 'group_quizzes_v1';
  late Box<dynamic> _groupQuizzes;
  bool _homeSyncStarted = false;

  static const _documentsBoxName = 'documents';
  static const _imageSyncBoxName = 'image_sync_v2';
  static const _imageCacheCapacity = 4;

  /// ページ画像(1枚ずつのファイル)。
  late ImageFiles _images;
  late Box<dynamic> _documents;
  late Box<dynamic> _imageSync;
  final Map<String, ui.Image> _imageCache = {};

  Future<void> _documentWriteTail = Future.value();

  String _syncId = '';

  @visibleForTesting
  void attachDocumentsBoxForTest(Box<dynamic> box) => _documents = box;

  @visibleForTesting
  void attachImagesForTest(ImageFiles images) => _images = images;

  /// Hive は呼び出し側(main)で initFlutter 済みである前提。
  Future<void> init() async {
    final docs = await getApplicationDocumentsDirectory();
    _images = ImageFiles(Directory('${docs.path}/study_app/images'));
    await _images.init();
    if (AppWindows.isHost) {
      // ほかのウィンドウは、まだ古いboxにある画像をホストに頼んで受け取る。
      AppBoxes.hostOps['images.get'] =
          (args) async => await ensureImageBytes(args['key'] as String? ?? '');
      // 古いbox(全部をメモリに読むため2GBで起動できなくなった)からファイルへ移す。
      // 起動を待たせないよう、裏で少しずつ進める。
      unawaited(_images.migrateLegacy());
    }
    _documents = await AppBoxes.open(_documentsBoxName);
    _imageSync = await AppBoxes.open(_imageSyncBoxName);
    _groupQuizzes = await AppBoxes.open(_groupQuizzesBoxName);
  }

  /// 他の端末・ほかのウィンドウの変更を取り込んだノートのID
  /// (開いているノートの更新に使う)。
  Stream<String> get remoteDocumentChanges {
    final controller = StreamController<String>.broadcast();
    final subscriptions = <StreamSubscription<Object?>>[];
    controller.onListen = () {
      subscriptions
        ..add(homeSync.remoteChanges.listen(controller.add))
        ..add(AppBoxes.externalChanges
            .where((c) => c.$1 == _documentsBoxName && c.$2 is String)
            .listen((c) => controller.add(c.$2! as String)));
    };
    controller.onCancel = () async {
      for (final s in subscriptions) {
        await s.cancel();
      }
      subscriptions.clear();
    };
    return controller.stream;
  }

  /// 以前のFirebase同期の連携コード。手元に無い画像をFirebaseから読む
  /// (自宅サーバーへの移行用)ためだけに使う。同期そのものは自宅サーバー。
  void setSyncId(String id) {
    _syncId = id;
    if (_homeSyncStarted) return;
    _homeSyncStarted = true;
    unawaited(_startHomeSync());
  }

  Future<void> _startHomeSync() async {
    await homeSync.start();
    // 録音と、その文字起こし・要約も同期する。
    if (!AppWindows.isHost) {
      // 2つ目以降のウィンドウ: 送受信はホストが行う。ここでは各機能の
      // 受け取り口だけつなぎ、手元の表示に使う。
      FolderStore.instance.attach(homeSync);
      QuizProgress.attach(homeSync);
      AgendaService.instance.attach(homeSync);
      SapuriService.instance.attach(homeSync);
      BriefService.instance.attach(homeSync);
      StudyGoals.instance.attach(homeSync);
      RefBooks.instance.attach(homeSync);
      ClassQuestions.instance.attach(homeSync);
      SecretaryService.instance.attach(homeSync);
      await FlashcardStore.instance.load();
      FlashcardStore.instance.attach(homeSync);
      return;
    }
    await RecordingSync.instance.attach(homeSync);
    // ノートの画像と文字の配置を前もって手元に保存しておく(開くたびにサーバーから読み込まない)。
    // 受信のたび・起動時・Wi-Fi に戻ったときに、足りない分だけ取ってくる。条件は設定(端末ごと)。
    homeSync.afterPull(kickPrefetch);
    prefetchEnvironment.changes
        .listen((_) => unawaited(kickPrefetch()), onError: (Object _) {});
    // 低電力モードで止めていた分は、電源につながった・低電力モードが切れたときに続ける。
    PowerSaver.instance.changes.listen((saving) {
      if (!saving) unawaited(kickPrefetch());
    });
    unawaited(kickPrefetch());
    // 空のフォルダやフォルダの色も同期する。
    FolderStore.instance.attach(homeSync);
    // 暗記モードの途中の進み具合(続きから)。
    QuizProgress.attach(homeSync);
    // 学習マネージャーの予定と目標。
    AgendaService.instance.attach(homeSync);
    // スタディサプリの受講予定表(サーバーが作る)と自己申告。
    SapuriService.instance.attach(homeSync);
    BriefService.instance.attach(homeSync);
    StudyGoals.instance.attach(homeSync);
    RefBooks.instance.attach(homeSync);
    // 授業でわからなかったこと(予定づくりで振り返りのタスクになる)。
    ClassQuestions.instance.attach(homeSync);
    // 秘書がアプリを操作する命令の口(`secretary:appcmd:`)。`secretary:` の受け口より先に付ける。
    await FlashcardStore.instance.load();
    secretaryActions =
        SecretaryActions(repo: this, backend: HomeSecretaryBackend(this))
          ..attach(homeSync);
    // 秘書との会話・声かけ・承認待ち。
    SecretaryService.instance.attach(homeSync);
    // 教材から作ったフラッシュカードと、その覚え具合。
    FlashcardStore.instance.attach(homeSync);
    await _importLegacyGroupQuizzes();
  }

  /// Firebaseにだけあったグループ問題を、一度だけ端末と自宅サーバーへ移す。
  Future<void> _importLegacyGroupQuizzes() async {
    final col = _groupQuizzesCol;
    if (col == null || _imageSync.get('legacyGroupQuizzesImported') == true) {
      return;
    }
    try {
      final snapshot = await col.get();
      for (final d in snapshot.docs) {
        if (_groupQuizzes.containsKey(d.id)) continue;
        await _groupQuizzes.put(d.id, d.data());
        await homeSync.putKv('groupQuiz:${d.id}', d.data());
      }
      await _imageSync.put('legacyGroupQuizzesImported', true);
    } catch (error) {
      debugPrint('Legacy group quiz import failed: $error');
    }
  }

  // ---- HomeSyncLocal(同期エンジンからの読み書き) ----

  @override
  Iterable<String> localDocumentIds() =>
      _documents.keys.whereType<String>().toList();

  @override
  Map<String, dynamic>? localDocumentJson(String id) {
    final value = _documents.get(id);
    return value is Map ? Map<String, dynamic>.from(value) : null;
  }

  @override
  Future<void> putLocalDocumentJson(String id, Map<String, dynamic> json) =>
      _enqueueDocumentWrite(() => _documents.put(id, json));

  @override
  Future<void> mergeLocalDocumentJson(
    String id,
    Future<Map<String, dynamic>?> Function(Map<String, dynamic>? current) merge,
  ) =>
      _enqueueDocumentWrite(() async {
        final current = localDocumentJson(id);
        final next = await merge(current);
        if (next != null) await _documents.put(id, next);
      });

  @override
  Future<void> removeLocalDocument(String id) =>
      _enqueueDocumentWrite(() => _documents.delete(id));

  @override
  Set<String> imageKeysOfJson(Map<String, dynamic> json) {
    // 全ストロークを作り直す fromJson は通さず、JSONから画像のキーだけ拾う
    // (`referencedImageKeys` と同じ範囲: 背景・元画像・配置画像)。
    final keys = <String>{};
    final pages = json['pages'];
    if (pages is! List) return keys;
    for (final page in pages) {
      if (page is! Map) continue;
      final img = page['img'];
      if (img is String) keys.add(img);
      final original = page['originalImageKey'];
      if (original is String) keys.add(original);
      final notes = page['imageNotes'];
      if (notes is List) {
        for (final n in notes) {
          if (n is Map && n['imageKey'] is String) {
            keys.add(n['imageKey'] as String);
          }
        }
      }
    }
    keys.remove('');
    return keys;
  }

  /// 自動の文字起こしで保存した「文字の配置」の blob のキー(ページの `tlk`)。
  Set<String> textLayoutKeysOfJson(Map<String, dynamic> json) {
    final keys = <String>{};
    final pages = json['pages'];
    if (pages is! List) return keys;
    for (final page in pages) {
      if (page is Map && page['tlk'] is String) keys.add(page['tlk'] as String);
    }
    keys.remove('');
    return keys;
  }

  @override
  Future<void> putLocalGroupQuiz(String id, Map<String, dynamic>? json) async {
    if (json == null) {
      await _groupQuizzes.delete(id);
    } else {
      await _groupQuizzes.put(id, json);
    }
  }

  Future<void> _enqueueDocumentWrite(Future<void> Function() operation) {
    final result = _documentWriteTail.then((_) => operation());
    _documentWriteTail = result.catchError(
      (Object error, StackTrace stackTrace) {
        // 1回の失敗で後続のローカル保存まで止めない。
        debugPrint('Document write failed: $error\n$stackTrace');
      },
    );
    return result;
  }

  /// 画面離脱時のflushなど、すでにrepositoryへ渡った書き込みが
  /// 完了するまで待つ。Share Extensionから既存ノートに追加する
  /// 直前に使い、編集画面の古いsnapshotとの上書き競合を防ぐ。
  Future<void> waitForPendingDocumentWrites() => _documentWriteTail;

  /// 画像manifest／旧版の直接Blobを保存するコレクション。
  CollectionReference<Map<String, dynamic>> _imagesColFor(String syncId) {
    return FirebaseFirestore.instance
        .collection('users')
        .doc(syncId)
        .collection('images');
  }

  CollectionReference<Map<String, dynamic>>? get _groupQuizzesCol {
    if (_syncId.isEmpty) return null;
    return FirebaseFirestore.instance
        .collection('users')
        .doc(_syncId)
        .collection('groupQuizzes');
  }

  Reference _imageRefFor(String syncId, String key) {
    return FirebaseStorage.instance.ref('users/$syncId/images/$key.jpg');
  }

  StudyDocument? _parseDoc(Object? v) {
    try {
      return StudyDocument.fromJson(Map<String, dynamic>.from(v as Map));
    } catch (_) {
      // 壊れたデータは読み飛ばす
      return null;
    }
  }

  List<StudyDocument> _sortedDocs(Iterable<StudyDocument> docs) =>
      docs.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  /// Share Extensionなど、一覧の購読開始前にID指定で保存先を解決する用。
  /// 壊れたデータや削除済みIDはnullとし、別の既存ノートへは返さない。
  StudyDocument? documentById(String id) {
    final value = _documents.get(id);
    if (value is! Map) return null;
    try {
      return StudyDocument.fromJson(Map<String, dynamic>.from(value));
    } catch (_) {
      return null;
    }
  }

  /// ドキュメント一覧をリアルタイム購読する。ローカルboxが読み取りの
  /// 単一ソース(同期中の変更もsetSyncIdのリスナー経由でboxに反映される)。
  Stream<List<StudyDocument>> watchAll() async* {
    // 初回だけ全件を読み、あとは変わったkeyの1件だけ読み直す
    // (保存のたびに全ノートの全ストロークを変換し直さない)。
    final cache = <dynamic, StudyDocument>{};
    for (final k in _documents.keys) {
      final d = _parseDoc(_documents.get(k));
      if (d != null) cache[k] = d;
    }
    yield _sortedDocs(cache.values);
    yield* _documents.watch().map((event) {
      if (event.deleted) {
        cache.remove(event.key);
      } else {
        final d = _parseDoc(_documents.get(event.key));
        if (d == null) {
          cache.remove(event.key);
        } else {
          cache[event.key] = d;
        }
      }
      return _sortedDocs(cache.values);
    });
  }

  /// 編集画面が、保存の直前の統合に使う口を登録する(`save`の形を変えないため、別に持つ)。
  /// [basis]は、その画面が最後に読んだ/書いたノートの内容。登録すると、書く直前に
  /// Hive の最新を読み、その後に他の端末・ウィンドウが足したページ・手書き・文字を取り込んでから書く
  /// (古い内容で相手の書き込みを消さない)。書いた内容は[onWritten]へ渡す
  /// ([merged]は他の端末の分を取り込んだとき true)。
  void registerSaveHook(
    StudyDocument doc, {
    required Map<String, dynamic>? Function() basis,
    required void Function(
            Map<String, dynamic> written, Map<String, dynamic> own, bool merged)
        onWritten,
  }) =>
      _saveHooks[doc] = (basis: basis, onWritten: onWritten);

  void unregisterSaveHook(StudyDocument doc) => _saveHooks[doc] = null;

  final Expando<
      ({
        Map<String, dynamic>? Function() basis,
        void Function(
            Map<String, dynamic>, Map<String, dynamic>, bool) onWritten,
      })> _saveHooks = Expando();

  /// [own](この書き手の今の内容)に版を付け、Hive の最新と混ぜて書く。書いた内容を返す。
  /// 基準は、保存フックがあればその画面が知っていた内容、無ければ Hive の今の内容
  /// (保存の直前に読み直す経路用。知らない書き手の基準に Hive を使ってはいけない)。
  /// 順番待ちの中で呼ぶこと。
  Future<({Map<String, dynamic> written, Map<String, dynamic> stamped})>
      _writeStamped(StudyDocument doc, Map<String, dynamic> own,
          {({
            Map<String, dynamic>? Function() basis,
            void Function(
                Map<String, dynamic>, Map<String, dynamic>, bool) onWritten,
          })? hook}) async {
    final latest = localDocumentJson(doc.id);
    final basis = hook?.basis() ?? latest;
    final stamped = DocCrdt.stamp(own, basis, Hlc.shared);
    var data = stamped;
    // 他の端末・ウィンドウが書いていたら、その分と混ぜる(自分が消したものは墓石で消えたまま、
    // 相手が足したものは残る)。誰も書いていなければ(更新時刻が基準と同じ)混ぜない。
    if (latest != null &&
        basis != null &&
        latest['updated'] != basis['updated']) {
      Hlc.shared.observe(DocCrdt.maxVersion(latest));
      data = DocCrdt.mergeDoc(stamped, latest, gcBeforeMs: DocCrdt.gcBefore());
    }
    await _documents.put(doc.id, data);
    return (written: data, stamped: stamped);
  }

  Future<void> save(StudyDocument doc) async {
    doc.updatedAt = DateTime.now();
    final hook = _saveHooks[doc];
    final own = doc.toJson();
    var data = own;
    await _enqueueDocumentWrite(() async {
      final r = await _writeStamped(doc, own, hook: hook);
      data = r.written;
      hook?.onWritten(r.written, r.stamped, !identical(r.written, r.stamped));
    });
    if (data['sync'] == true) {
      // ローカル保存は待たせず、変更をまとめて自宅サーバーへ送る。
      homeSync.schedulePush(doc.id);
    }
  }

  /// ノートを「読む → [edit] で直す → 版を付けて書く」まで、ほかの書き込みと並ばないよう一続きで行う
  /// (秘書の操作用。編集画面の保存と同じ書き方なので、開いているノートにも [homeSync] 経由で反映する)。
  /// ノートが無ければ null。[edit] が例外を投げたら、何も書かずにその例外を返す。
  ///
  /// [touch] を false にすると「更新日時」を動かさない(お気に入り・移動・名前変更・ゴミ箱など、
  /// 中身を変えない操作で、一覧の並びやサムネイルを変えないため)。
  Future<StudyDocument?> editDocument(
    String id,
    FutureOr<void> Function(StudyDocument doc) edit, {
    bool touch = true,
  }) async {
    StudyDocument? result;
    await _enqueueDocumentWrite(() async {
      final doc = documentById(id);
      if (doc == null) return;
      await edit(doc);
      if (touch) doc.updatedAt = DateTime.now();
      await _writeStamped(doc, doc.toJson());
      result = doc;
    });
    final doc = result;
    if (doc == null) return null;
    if (doc.syncEnabled) homeSync.schedulePush(id);
    // 開いている編集画面に、他の端末の変更と同じ流れで反映する。
    homeSync.announceNoteChanged(id);
    return doc;
  }

  Iterable<String> _imageKeysOf(StudyDocument doc) => referencedImageKeys(doc);

  /// 起動・前面復帰時など、今すぐ自宅サーバーと送受信する。
  Future<void> repairImageSync() async {
    await homeSync.syncNow();
    // サーバーから消えている画像は、送り済みの印を外して送り直す。
    await homeSync.repairBlobs();
  }

  Future<void> deleteDocument(StudyDocument doc) async {
    await _enqueueDocumentWrite(() => _documents.delete(doc.id));
    final keys = [
      ..._imageKeysOf(doc),
      for (final p in doc.pages)
        if (p.textLayoutKey != null) p.textLayoutKey!,
    ];
    if (doc.syncEnabled) {
      unawaited(homeSync.removeRemote(doc.id, keys));
    }
    // 貼り付けで他のノートと共有している画像は消さない(他のノートから画像が消えるため)。
    final shared = _imageKeysUsedByOthers(doc.id);
    for (final key in keys) {
      if (shared.contains(key)) continue;
      await deleteImage(key);
    }
  }

  /// [exceptId] 以外のノート(ゴミ箱の中も含む)が参照している画像のキー。
  Set<String> _imageKeysUsedByOthers(String exceptId) {
    final keys = <String>{};
    for (final id in localDocumentIds()) {
      if (id == exceptId) continue;
      final json = localDocumentJson(id);
      if (json != null) {
        keys
          ..addAll(imageKeysOfJson(json))
          ..addAll(textLayoutKeysOfJson(json));
      }
    }
    return keys;
  }

  /// プリントごとのクラウド同期ON/OFFを切り替える。
  /// ONにした場合はドキュメント本体と全画像を自宅サーバーへ送り、
  /// OFFにした場合はサーバー上のコピーを削除する(ローカルは残す)。
  Future<void> setDocumentSync(StudyDocument doc, bool enabled) async {
    doc.syncEnabled = enabled;
    doc.updatedAt = DateTime.now();
    final own = doc.toJson();
    await _enqueueDocumentWrite(() => _writeStamped(doc, own));
    if (enabled) {
      homeSync.schedulePush(doc.id);
    } else {
      unawaited(homeSync.removeRemote(doc.id, const []));
    }
  }

  /// 教科横断の「今日の復習」など、単一のDocumentControllerを介さずに
  /// 付箋の正誤を記録する(document_controllerのrecordAnswerと同じ処理)。
  Future<void> recordStickerAnswer(StudyDocument doc, StudyPage page,
      Sticker sticker, ReviewGrade grade) async {
    final now = DateTime.now();
    applySrs(sticker, grade, now);
    doc.reviews.add(ReviewRecord(
      stickerId: sticker.id,
      pageId: page.id,
      label: sticker.label,
      at: now,
      correct: grade.recalled,
      grade: grade,
    ));
    await save(doc);
  }

  /// グループ横断のAI問題セット一覧(端末に保存し、自宅サーバーで同期する)。
  Stream<List<GroupQuizBatch>> watchGroupQuizzes() async* {
    yield _localGroupQuizzes();
    yield* _groupQuizzes.watch().map((_) => _localGroupQuizzes());
  }

  List<GroupQuizBatch> _localGroupQuizzes() {
    final batches = <GroupQuizBatch>[];
    for (final value in _groupQuizzes.values) {
      try {
        batches.add(
            GroupQuizBatch.fromJson(Map<String, dynamic>.from(value as Map)));
      } catch (_) {
        // 壊れたデータは読み飛ばす
      }
    }
    batches.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return batches;
  }

  Future<void> saveGroupQuizBatch(GroupQuizBatch batch) async {
    final json = batch.toJson();
    await _groupQuizzes.put(batch.id, json);
    await homeSync.putKv('groupQuiz:${batch.id}', json);
  }

  Future<void> deleteGroupQuizBatch(GroupQuizBatch batch) async {
    await _groupQuizzes.delete(batch.id);
    await homeSync.putKv('groupQuiz:${batch.id}', null);
  }

  Future<Uint8List?> _downloadImage(String key) async {
    final syncId = _syncId;
    if (syncId.isEmpty) return null;
    try {
      final bytes = await _imageRefFor(syncId, key).getData(maxCloudImageBytes);
      if (bytes != null) return bytes;
    } catch (_) {
      // Storageに無い場合はFirestoreの分割画像／旧Blobを試す。
    }
    return _downloadImageFromFirestore(syncId, key);
  }

  Future<Uint8List?> _downloadImageFromFirestore(
    String syncId,
    String key,
  ) async {
    try {
      final imageDocument = _imagesColFor(syncId).doc(key);
      // 過去の取得失敗が永続キャッシュに残っている場合もあるため、
      // 画像本体はサーバーの最新状態を明示的に取得する。
      final snapshot = await imageDocument.get(
        const GetOptions(source: Source.server),
      );
      final data = snapshot.data();
      if (data == null) return null;

      // Storage移行前の単一Blob形式も継続して読める。
      final legacyBytes = _firestoreBytes(data['bytes']);
      if (legacyBytes != null) return legacyBytes;
      if (data['format'] != 'chunks-v1') return null;

      final chunkCount = (data['chunkCount'] as num?)?.toInt();
      final byteLength = (data['byteLength'] as num?)?.toInt();
      if (chunkCount == null ||
          byteLength == null ||
          chunkCount <= 0 ||
          chunkCount > maxCloudImageChunks ||
          byteLength <= 0 ||
          byteLength > maxCloudImageBytes) {
        throw const FormatException('画像manifestが不正です');
      }

      final chunks = List<Uint8List?>.filled(chunkCount, null);
      const downloadConcurrency = 8;
      for (var start = 0; start < chunkCount; start += downloadConcurrency) {
        final end = (start + downloadConcurrency < chunkCount)
            ? start + downloadConcurrency
            : chunkCount;
        final snapshots = await Future.wait([
          for (var index = start; index < end; index++)
            imageDocument
                .collection('chunks')
                .doc(index.toString().padLeft(4, '0'))
                .get(const GetOptions(source: Source.server)),
        ]);
        for (var offset = 0; offset < snapshots.length; offset++) {
          final value = snapshots[offset].data()?['bytes'];
          final bytes = _firestoreBytes(value);
          if (bytes == null) {
            throw FormatException(
              '画像チャンク${start + offset}が不足または不正です'
              ' (exists: ${snapshots[offset].exists}, type: ${value.runtimeType})',
            );
          }
          chunks[start + offset] = bytes;
        }
      }
      return joinCloudImage(
        chunks.cast<Uint8List>(),
        expectedLength: byteLength,
      );
    } catch (error, stackTrace) {
      debugPrint('Firestore image download failed: $error\n$stackTrace');
      return null;
    }
  }

  /// FirestoreのApple SDKはバージョンやキャッシュ経路により
  /// BlobをUint8Listや`List<dynamic>`として返すことがある。
  /// いずれも同じ原始バイトとして扱う。
  Uint8List? _firestoreBytes(Object? value) {
    if (value is Blob) return value.bytes;
    return normalizeCloudImageBytes(value);
  }

  /// 画像を保存する。ローカル(Hive)には渡されたバイト列をそのまま保存する
  /// (端末内保存に上限は関係ないため画質はそのまま)。[sync]がtrueのときだけ
  /// 同じバイト列をクラウドへも非同期にアップロードする。Storageが未作成の
  /// プロジェクトではFirestoreの分割Blobへ自動フォールバックする。
  Future<String> saveImage(Uint8List bytes, {bool sync = true}) async {
    final key = newId();
    await saveImageWithKey(key, bytes, sync: sync);
    return key;
  }

  /// 指定キーで画像を保存する(zip読み込みでの復元用)。
  Future<void> saveImageWithKey(String key, Uint8List bytes,
      {bool sync = true}) async {
    // 自宅サーバーへは、この画像を使うノートを送るときに一緒に置く。
    await _images.write(key, bytes);
  }

  Future<void> deleteImage(String key) async {
    _imageCache.remove(key)?.dispose();
    await _images.delete(key);
  }

  @override
  Uint8List? imageBytes(String key) => _images.read(key);

  /// ローカルキャッシュに無ければStorage、Firestore分割画像、旧単一Blobの
  /// 順で取得して補う。送信直後の一時的な未反映を短い再試行で吸収する。
  Future<Uint8List?> ensureImageBytes(String key) async {
    // ファイルは非同期で読む(画面の描画を止めない)。
    final cached = await _images.readAsync(key);
    if (cached != null) return cached;
    if (AppWindows.isHost) {
      // まだ古いboxに残っている画像なら、ファイルにしてから返す。
      final legacy = await _images.legacyBytes(key);
      if (legacy != null) {
        await _images.write(key, legacy);
        return legacy;
      }
    } else {
      // ほかのウィンドウでは、ホストに頼む(古いboxやサーバーから取ってくる)。
      final fromHost = await AppBoxes.askHost('images.get', {'key': key});
      if (fromHost is Uint8List) return fromHost;
    }
    const retryDelays = [
      Duration.zero,
      Duration(milliseconds: 600),
      Duration(seconds: 2),
    ];
    for (final delay in retryDelays) {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      final fromHome = await homeSync.downloadImage(key);
      if (fromHome != null) {
        await _images.write(key, fromHome);
        return fromHome;
      }
      // 自宅サーバーへ移す前にFirebaseへ送った画像は、Firebaseから読んで移す。
      final legacy = await _downloadImage(key);
      if (legacy != null) {
        await _images.write(key, legacy);
        unawaited(homeSync.uploadImage(key, legacy));
        return legacy;
      }
    }
    return null;
  }

  /// 手元(無ければサーバー)から blob(文字の配置など)を読む。1回だけ試す。
  /// ページの画像と違い、無ければ null(待って試し直さない)。
  Future<Uint8List?> ensureBlobBytes(String key) async {
    final cached = await _images.readAsync(key);
    if (cached != null) return cached;
    if (!AppWindows.isHost) {
      final fromHost = await AppBoxes.askHost('images.get', {'key': key});
      return fromHost is Uint8List ? fromHost : null;
    }
    final fromHome = await homeSync.downloadImage(key);
    if (fromHome != null) await _images.write(key, fromHome);
    return fromHome;
  }

  /// blob(文字の配置など)を手元に保存する。
  Future<void> saveBlobLocal(String key, Uint8List bytes) =>
      _images.write(key, bytes);

  // ---- 前もって保存 ----

  /// 通信・電源の状態(テストで差し替える)。
  PrefetchEnvironment prefetchEnvironment = DevicePrefetchEnvironment();

  /// iOS のバックグラウンドのダウンロード(アプリを閉じても Wi-Fi のときに取り続ける)。
  BackgroundBlobDownloads backgroundDownloads = NativeBackgroundBlobDownloads();

  bool _prefetching = false;

  /// 「手元の画像を消す」を押したあと、再起動か設定の変更まで前もって保存を止める。
  bool _prefetchPaused = false;

  /// 取れなかったキーと、そのとき(しばらく取りに行かない)。
  final Map<String, DateTime> _prefetchMisses = {};
  static const _prefetchRetryAfter = Duration(minutes: 10);

  late final AutoOcr autoOcr = AutoOcr(
    this,
    // macOS はいつでも。iOS は前もって保存してよいときだけ。
    allowed: () async =>
        defaultTargetPlatform == TargetPlatform.macOS ||
        await prefetchAllowed(),
  );

  /// いまの設定と通信・電源の状態で、前もって保存してよいか。
  Future<bool> prefetchAllowed({PrefetchMode? mode}) async {
    if (_prefetchPaused) return false;
    // 低電力モードで電源につながっていないときは、裏の取り込み・文字起こしを控える
    // (つながった・低電力モードが切れたら [PowerSaver.changes] で続ける)。
    if (await PowerSaver.instance.shouldDefer()) return false;
    return prefetchAllowedBy(
        mode ?? PrefetchSettings.load(), prefetchEnvironment);
  }

  /// 設定を変える(止めていた分も、また始められる)。
  void setPrefetchMode(PrefetchMode mode) {
    PrefetchSettings.save(mode);
    _prefetchPaused = false;
    if (mode == PrefetchMode.off) unawaited(_cancelBackgroundDownloads());
    unawaited(kickPrefetch());
  }

  /// 前もって保存と、自動の文字起こしを始める(ホストのウィンドウだけ)。
  /// すでに動いていれば何もしない。続けて動かすので、終わるまで待たなくてよい。
  Future<void> kickPrefetch() async {
    if (!AppWindows.isHost) return;
    await Future.wait([prefetchAllImages(), autoOcr.run()]);
  }

  /// ゴミ箱にないノートの画像(と文字の配置)のうち、手元に無いものをサーバーから取ってきて保存する。
  /// 新しく更新されたノートから順に。iPhone・iPad では2枚まで並べて、パソコンは1枚ずつ。
  /// 始める前と1枚ごとに設定の条件(Wi-Fi・充電)を確かめ、外れたら止める。
  @visibleForTesting
  Future<int> prefetchAllImages(
      {Future<Uint8List?> Function(String key)? download,
      PrefetchMode? mode,
      int? parallel}) async {
    final useBackground = download == null && backgroundDownloads.available;
    download ??= homeSync.downloadImage;
    if (_prefetching) return 0;
    _prefetching = true;
    var fetched = 0;
    try {
      if (!await prefetchAllowed(mode: mode)) {
        // 「Wi-Fi で充電中」で充電をやめた・「しない」にしたときは、裏で頼んだ分もやめる。
        final current = mode ?? PrefetchSettings.load();
        if (useBackground &&
            (_prefetchPaused ||
                current == PrefetchMode.off ||
                current == PrefetchMode.wifiCharging)) {
          await _cancelBackgroundDownloads();
        }
        return 0;
      }
      if (useBackground) {
        try {
          return await _handToBackground();
        } catch (error) {
          // 古いアプリの本体などで使えないときは、これまでどおり開いている間に取る。
          debugPrint('Background prefetch failed, fetching in app: $error');
        }
      }
      final queue = await _missingBlobKeys();
      final workers = parallel ?? (PrefetchSettings.isDesktop ? 1 : 2);
      var stopped = false;
      Future<void> work() async {
        while (!stopped && queue.isNotEmpty) {
          final key = queue.removeAt(0);
          if (!await prefetchAllowed(mode: mode)) {
            stopped = true;
            return;
          }
          final bytes = await download!(key);
          if (bytes == null) {
            _prefetchMisses[key] = DateTime.now();
            continue;
          }
          await _images.write(key, bytes);
          _prefetchMisses.remove(key);
          fetched++;
        }
      }

      await Future.wait([for (var i = 0; i < workers; i++) work()]);
    } catch (error) {
      debugPrint('Image prefetch failed: $error');
    } finally {
      _prefetching = false;
    }
    return fetched;
  }

  /// 手元に無い画像を、iOS のバックグラウンドのダウンロードに頼む(新しいノートから順)。
  /// すでに頼んでいるもの・サーバーに無いものは頼まない。頼んだ数を返す。
  Future<int> _handToBackground() async {
    final api = homeSync.api;
    if (api == null) return 0;
    final queued = await backgroundDownloads.queuedKeys();
    final missing = [
      for (final key in await _missingBlobKeys())
        if (!queued.contains(key)) key
    ];
    final base = api.baseUrl;
    final anchors = api.client.rootCertificatePems;
    var added = 0;
    // 80個ずつ調べて、そのたびに頼む(開いている時間が短くても、調べた分は裏で取れる)。
    for (var start = 0; start < missing.length; start += 80) {
      if (start > 0 && !await prefetchAllowed()) break;
      final chunk =
          missing.sublist(start, (start + 80).clamp(0, missing.length));
      final paths = await api.blobFilePaths(chunk);
      final now = DateTime.now();
      for (final key in chunk) {
        if (!paths.containsKey(key)) _prefetchMisses[key] = now;
      }
      added += await backgroundDownloads.enqueue([
        for (final key in chunk)
          if (paths[key] case final path?)
            BackgroundBlobItem(
                key: key,
                url: '$base$path',
                name: _images.fileFor(key).path.split('/').last),
      ], headers: api.headers, anchors: anchors);
    }
    return added;
  }

  Future<void> _cancelBackgroundDownloads() async {
    if (!backgroundDownloads.available) return;
    try {
      await backgroundDownloads.cancelAll();
    } catch (error) {
      debugPrint('Background prefetch cancel failed: $error');
    }
  }

  /// 手元に無い画像と文字の配置のキー。新しく更新されたノートから順。
  Future<List<String>> _missingBlobKeys() async {
    final docs = <(String, Map<String, dynamic>)>[];
    for (final id in localDocumentIds()) {
      final json = localDocumentJson(id);
      if (json == null || json['trashed'] is String || json['sync'] == false) {
        continue;
      }
      docs.add(('${json['updated'] ?? ''}', json));
    }
    docs.sort((a, b) => b.$1.compareTo(a.$1));
    final now = DateTime.now();
    final seen = <String>{};
    final keys = <String>[];
    for (final (_, json) in docs) {
      for (final key in [
        ...textLayoutKeysOfJson(json),
        ...imageKeysOfJson(json),
      ]) {
        if (!seen.add(key)) continue;
        final missAt = _prefetchMisses[key];
        if (missAt != null && now.difference(missAt) < _prefetchRetryAfter) {
          continue;
        }
        if (await _images.fileFor(key).exists()) continue;
        keys.add(key);
      }
    }
    return keys;
  }

  /// 手元に保存したファイルの大きさ(バイト)。
  Future<int> localBlobBytes() => _images.totalBytes();

  /// 手元に無い画像・文字の配置の数(これから取ってくる分)。
  Future<int> prefetchRemaining() async => (await _missingBlobKeys()).length;

  /// 手元の画像(と文字の配置)を消す。サーバーにあると分かっているものだけで、
  /// まだ送っていないものは消さない。消した数を返す。
  /// そのあと再起動か設定の変更まで、前もって保存を止める(すぐ取り直さないため)。
  Future<int> clearLocalBlobs({bool Function(String key)? onServer}) async {
    final isOnServer = onServer ?? homeSync.isBlobOnServer;
    _prefetchPaused = true;
    await _cancelBackgroundDownloads();
    final keys = <String>{};
    for (final id in localDocumentIds()) {
      final json = localDocumentJson(id);
      if (json == null) continue;
      keys
        ..addAll(imageKeysOfJson(json))
        ..addAll(textLayoutKeysOfJson(json));
    }
    var removed = 0;
    for (final key in keys) {
      if (!isOnServer(key)) continue;
      if (!await _images.fileFor(key).exists()) continue;
      await deleteImage(key);
      removed++;
    }
    return removed;
  }

  /// 前もって保存と自動の文字起こしのいまの様子(設定画面・秘書用)。
  Future<Map<String, dynamic>> prefetchStatus() async {
    final mode = PrefetchSettings.load();
    final onWifi = await prefetchEnvironment.onWifi();
    final charging = await prefetchEnvironment.isCharging();
    final remaining = await prefetchRemaining();
    final bytes = await localBlobBytes();
    final ocr = autoOcr;
    Map<String, dynamic>? background;
    if (backgroundDownloads.available) {
      try {
        background = await backgroundDownloads.status();
      } catch (_) {}
    }
    return {
      'mode': mode.id,
      'modeLabel': mode.label,
      'paused': _prefetchPaused,
      'onWifi': onWifi,
      'charging': charging,
      'powerSaving': PowerSaver.instance.saving,
      'allowedNow': await prefetchAllowed(),
      'running': _prefetching,
      'localBytes': bytes,
      'localSize': formatBytes(bytes),
      'imagesRemaining': remaining,
      if (background != null) 'background': background,
      'ocrAvailable': ocr.available(),
      'ocrRunning': ocr.running,
      'ocrPagesDone': ocr.donePages(),
      'ocrPagesRemaining': ocr.remainingPages(),
    };
  }

  /// デコード済み画像のLRUキャッシュ。ページ切り替えを速くする。
  Future<ui.Image> uiImage(String key) async {
    final cached = _imageCache.remove(key);
    if (cached != null) {
      _imageCache[key] = cached;
      return cached.clone();
    }
    final bytes = await ensureImageBytes(key);
    if (bytes == null) {
      throw StateError('image not found: $key');
    }
    final img = await decodeUiImage(bytes);
    _imageCache[key] = img;
    while (_imageCache.length > _imageCacheCapacity) {
      final oldest = _imageCache.keys.first;
      _imageCache.remove(oldest)?.dispose();
    }
    // キャッシュと画面で同じImageハンドルを共有しない。画面側が保持中でも
    // LRU削除やページ削除でキャッシュを安全にdisposeできる。
    return img.clone();
  }
}
