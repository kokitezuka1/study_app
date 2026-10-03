import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../models/models.dart';
import '../state/library_provider.dart';
import 'home_server.dart';
import 'home_sync_api.dart';
import 'import_service.dart';
import 'page_text_layout.dart';
import 'recording_insights.dart';
import 'repository.dart';

/// 学習支援の問題1件(PocketBaseの `assignments` の1行)。
///
/// サーバー(朝ルーチン)が問題PDFを作って `new` で置き、アプリが開いて
/// `in_progress`、手書きで解いて提出すると `submitted`、サーバーが採点して
/// `graded` になる。契約は家のサーバーの SERVER.md 3.1。
@immutable
class Assignment {
  const Assignment({
    required this.recordId,
    required this.assignmentId,
    this.kind = '',
    this.subject = '',
    this.title = '',
    this.forDate = '',
    this.due = '',
    this.source = const {},
    this.status = 'new',
    this.problemKey = '',
    this.answerKey = '',
    this.noteId = '',
    this.answerKeys = const [],
    this.submittedAt = '',
    this.result,
    this.content = const {},
  });

  final String recordId;
  final String assignmentId;
  final String kind;
  final String subject;
  final String title;
  final String forDate;
  final String due;
  final Map<String, dynamic> source;
  final String status;
  final String problemKey;
  final String answerKey;
  final String noteId;
  final List<String> answerKeys;
  final String submittedAt;
  final Map<String, dynamic>? result;

  /// PDFの代わりの、文章の問題・解答(学習マネージャーが作る問題など)。
  final Map<String, dynamic> content;

  String get problemsText => content['problems_markdown'] is String
      ? content['problems_markdown'] as String
      : '';
  String get answersText => content['answers_markdown'] is String
      ? content['answers_markdown'] as String
      : '';

  bool get hasProblems => problemKey.isNotEmpty || problemsText.isNotEmpty;
  bool get hasAnswers => answerKey.isNotEmpty || answersText.isNotEmpty;

  static Assignment? fromRecord(Map<String, dynamic> r) {
    final id = r['assignment_id'];
    if (id is! String || id.isEmpty || r['deleted'] == true) return null;
    String str(String key) => r[key] is String ? r[key] as String : '';
    final result = r['result'];
    final source = r['source'];
    final content = r['content'];
    return Assignment(
      recordId: str('id'),
      assignmentId: id,
      kind: str('kind'),
      subject: str('subject'),
      title: str('title'),
      forDate: str('for_date'),
      due: str('due'),
      source: source is Map ? source.cast<String, dynamic>() : const {},
      status: str('status').isEmpty ? 'new' : str('status'),
      problemKey: str('problem_key'),
      answerKey: str('answer_key'),
      noteId: str('note_id'),
      answerKeys: [
        for (final k
            in r['answer_keys'] is List ? r['answer_keys'] as List : const [])
          if (k is String) k,
      ],
      submittedAt: str('submitted_at'),
      result: result is Map && result.isNotEmpty
          ? result.cast<String, dynamic>()
          : null,
      content: content is Map ? content.cast<String, dynamic>() : const {},
    );
  }

  Map<String, dynamic> toRecord() => {
        'id': recordId,
        'assignment_id': assignmentId,
        'kind': kind,
        'subject': subject,
        'title': title,
        'for_date': forDate,
        'due': due,
        'source': source,
        'status': status,
        'problem_key': problemKey,
        'answer_key': answerKey,
        'note_id': noteId,
        'answer_keys': answerKeys,
        'submitted_at': submittedAt,
        'result': result ?? const {},
        'content': content,
      };

  String get displayTitle => title.isNotEmpty
      ? title
      : [subject, kindLabel].where((s) => s.isNotEmpty).join(' ');

  String get kindLabel => switch (kind) {
        'quiz_prep' => '小テスト対策',
        'daily' => '今日の問題',
        'review' => '復習',
        _ => '問題',
      };

  String get statusLabel => switch (status) {
        'new' => '未着手',
        'in_progress' => '取り組み中',
        'submitted' => '採点待ち',
        'graded' => '採点済み',
        _ => status,
      };

  /// まだ自分がやること(未着手・取り組み中)。
  bool get todo => status == 'new' || status == 'in_progress';

  int? get score => (result?['score'] as num?)?.toInt();
  int? get total => (result?['total'] as num?)?.toInt();

  List<String> get weakTags => [
        for (final t in result?['weak_tags'] is List
            ? result!['weak_tags'] as List
            : const [])
          if (t is String) t,
      ];

  /// 出題範囲の短い説明(source.ranges と books)。
  String get rangeText => [
        for (final key in const ['ranges', 'books'])
          for (final v in source[key] is List ? source[key] as List : const [])
            if (v is String) v,
      ].join('、');
}

/// 学習支援の問題の一覧・取り込み・提出。
class AssignmentService extends ChangeNotifier {
  AssignmentService._();

  static final instance = AssignmentService._();

  static const _cacheKey = 'assignmentsCache';
  static const collection = 'assignments';

  List<Assignment> items = const [];
  bool loading = false;
  String? lastError;

  static Box<dynamic>? get _box =>
      Hive.isBoxOpen('settings') ? Hive.box<dynamic>('settings') : null;

  /// 前回取得した一覧(サーバーに届かないときも表示できるように)。
  void loadCache() {
    final raw = _box?.get(_cacheKey);
    if (raw is! List) return;
    items = [
      for (final r in raw)
        if (r is Map) Assignment.fromRecord(r.cast<String, dynamic>()),
    ].whereType<Assignment>().toList();
    notifyListeners();
  }

  /// 期限が今日までで、まだやっていない問題の数(一覧のボタンのバッジ)。
  int get todoCount {
    final today = _today();
    return items
        .where((a) =>
            a.todo && (a.forDate.isEmpty || a.forDate.compareTo(today) <= 0))
        .length;
  }

  Assignment? forNote(String noteId) {
    for (final a in items) {
      if (a.noteId == noteId) return a;
    }
    return null;
  }

  static String _today() {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${now.year}-${two(now.month)}-${two(now.day)}';
  }

  static HomeSyncApi _api(StudyRepository repo) {
    final api = repo.homeSync.api;
    if (api == null) {
      throw HomeServerException('自宅サーバーにつながっていません');
    }
    return api;
  }

  Future<void> refresh(StudyRepository repo) async {
    if (loading) return;
    loading = true;
    notifyListeners();
    try {
      final records = await _api(repo).list(
        collection,
        filter: 'deleted != true',
        sort: '-for_date,-created',
      );
      items =
          records.map(Assignment.fromRecord).whereType<Assignment>().toList();
      lastError = null;
      unawaited(_box?.put(_cacheKey, [for (final a in items) a.toRecord()]));
    } catch (error) {
      lastError = '$error';
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  void _replace(Assignment updated) {
    items = [
      for (final a in items)
        a.assignmentId == updated.assignmentId ? updated : a,
    ];
    unawaited(_box?.put(_cacheKey, [for (final a in items) a.toRecord()]));
    notifyListeners();
  }

  Future<Assignment> _patch(
      StudyRepository repo, Assignment a, Map<String, Object?> data) async {
    final record = await _api(repo).patch(collection, a.recordId, {
      ...data,
      'device': repo.homeSync.device,
      'edited': DateTime.now().millisecondsSinceEpoch,
    });
    final updated = Assignment.fromRecord(record) ?? a;
    _replace(updated);
    return updated;
  }

  /// 問題を開く。初めてなら問題PDFをノートとして取り込み、取り組み中にする。
  Future<StudyDocument> open(
    Assignment a, {
    required StudyRepository repo,
    required LibraryProvider library,
    ImportService? importService,
    ValueChanged<String>? onProgress,
  }) async {
    final existing = a.noteId.isEmpty ? null : repo.documentById(a.noteId);
    if (existing != null && !existing.trashed) return existing;
    if (!a.hasProblems) throw HomeServerException('問題がまだありません');
    final import = importService ?? ImportService();
    final List<Uint8List> images;
    if (a.problemKey.isEmpty) {
      // 文章の問題は、そのままページにする。
      onProgress?.call('ページを作っています…');
      images = await import.textPages(plainFromMarkdown(a.problemsText),
          title: a.displayTitle);
    } else {
      onProgress?.call('問題をダウンロードしています…');
      final pdf = await _api(repo).downloadBlob(a.problemKey);
      if (pdf == null || pdf.isEmpty) {
        throw HomeServerException('問題のPDFがサーバーに見つかりませんでした');
      }
      onProgress?.call('ページを作っています…');
      images = await import.fromPdfBytes(pdf);
    }
    final doc = await library.createDocument(
      title: a.displayTitle,
      subject: a.subject,
      group: '問題',
      images: images,
    );
    if (doc == null) throw HomeServerException('ノートを作れませんでした');
    await _patch(repo, a, {
      'note_id': doc.id,
      if (a.status == 'new') 'status': 'in_progress',
    });
    return doc;
  }

  /// 手書きで解いたノートを提出する。各ページを(問題と手書きを重ねた)PNGにして
  /// blobs に置き、その key を answer_keys に書いて採点待ちにする。
  Future<Assignment> submit(
    Assignment a,
    StudyDocument doc, {
    required StudyRepository repo,
    ValueChanged<String>? onProgress,
  }) async {
    final api = _api(repo);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final keys = <String>[];
    for (var i = 0; i < doc.pages.length; i++) {
      onProgress?.call('ページを送っています(${i + 1}/${doc.pages.length})…');
      final key = submissionKey(a.assignmentId, stamp, i);
      await api.uploadBlob(key, await _renderPage(repo, doc.pages[i]));
      keys.add(key);
    }
    final submitted = await _patch(repo, a, {
      'status': 'submitted',
      'answer_keys': keys,
      'submitted_at': DateTime.now().toUtc().toIso8601String(),
    });
    unawaited(_requestGrading());
    return submitted;
  }

  /// 家のサーバーに、すぐ採点してもらう(届かなくても、10分ごとの見回りで採点される)。
  Future<void> _requestGrading() async {
    try {
      final config = HomeServerConfig.load();
      if (!config.hasAi) return;
      await HomeServerClient(config).request(
        'POST',
        '/ai/grade',
        body: utf8.encode('{}'),
        contentType: ContentType.json,
      );
    } catch (error) {
      debugPrint('Grading request failed: $error');
    }
  }

  /// 提出したページ画像の blobs の key。提出し直しても上書きしないよう、時刻を入れる。
  static String submissionKey(String assignmentId, int stamp, int pageIndex) =>
      'assignments/$assignmentId/submit-$stamp/p${(pageIndex + 1).toString().padLeft(2, '0')}.png';

  static Future<Uint8List> _renderPage(
      StudyRepository repo, StudyPage page) async {
    final image = await repo.uiImage(page.imageKey);
    try {
      return await PageTextLayoutService.renderPagePng(page, image,
          maxSide: 2400);
    } finally {
      image.dispose();
    }
  }

  static const _answersAddedKey = 'assignmentAnswersAdded';

  /// 解答をもうノートに加えたか(同じ解答を二重に入れないため)。
  bool answersAdded(Assignment a) {
    final added = _box?.get(_answersAddedKey);
    return added is List && added.contains(a.assignmentId);
  }

  /// 採点後に、解答のPDFを問題のノートの最後に加える。
  Future<StudyDocument> appendAnswers(
    Assignment a, {
    required StudyRepository repo,
    ImportService? importService,
  }) async {
    final doc = a.noteId.isEmpty ? null : repo.documentById(a.noteId);
    if (doc == null) throw HomeServerException('問題のノートがこの端末にありません');
    if (answersAdded(a)) return doc;
    final images =
        await answerPages(a, repo: repo, importService: importService);
    for (final bytes in images) {
      final image = await decodeUiImage(bytes);
      final key = await repo.saveImage(bytes, sync: doc.syncEnabled);
      doc.pages.add(StudyPage(
        id: newId(),
        imageKey: key,
        imageWidth: image.width.toDouble(),
        imageHeight: image.height.toDouble(),
      ));
      image.dispose();
    }
    doc.updatedAt = DateTime.now();
    await repo.save(doc);
    final added = _box?.get(_answersAddedKey);
    unawaited(_box?.put(_answersAddedKey, [
      if (added is List) ...added,
      a.assignmentId,
    ]));
    notifyListeners();
    return doc;
  }

  /// 解答のPDFを、ページ画像にして返す(採点後に見る)。
  Future<List<Uint8List>> answerPages(
    Assignment a, {
    required StudyRepository repo,
    ImportService? importService,
  }) async {
    if (a.answerKey.isEmpty) {
      if (a.answersText.isEmpty) throw HomeServerException('解答がありません');
      return (importService ?? ImportService()).textPages(
          plainFromMarkdown(a.answersText),
          title: '${a.displayTitle} 解答');
    }
    final pdf = await _api(repo).downloadBlob(a.answerKey);
    if (pdf == null || pdf.isEmpty) {
      throw HomeServerException('解答のPDFがサーバーに見つかりませんでした');
    }
    return (importService ?? ImportService()).fromPdfBytes(pdf);
  }
}
