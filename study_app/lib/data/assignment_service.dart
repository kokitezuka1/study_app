import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../models/models.dart';
import '../state/library_provider.dart';
import 'chat_edit_tools.dart';
import 'home_server.dart';
import 'home_sync_api.dart';
import 'import_service.dart';
import 'page_text_layout.dart';
import 'recording_insights.dart';
import 'repository.dart';
import 'app_boxes.dart';
import 'agenda_service.dart';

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

  /// 自分で採点する問題(コネクトなど)。提出の代わりに、いつでも解答を見られる。
  bool get selfGrade => content['self_grade'] == true;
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
        'translation' => '英文和訳',
        'english' => '英語の演習',
        'diagnostic' => '実力診断',
        'goal_practice' => '目標の練習',
        _ => '問題',
      };

  String get statusLabel => switch (status) {
        'new' => '未着手',
        'in_progress' => '取り組み中',
        'submitted' => '採点待ち',
        'graded' => selfGrade ? '解答確認済み' : '採点済み',
        _ => status,
      };

  /// 英文和訳の題(番号と英文)。キーボードで訳を入力して答えられる。
  List<({String no, String en})> get translationItems => [
        if (kind == 'translation')
          for (final i
              in content['items'] is List ? content['items'] as List : const [])
            if (i is Map && i['en'] is String)
              (no: '${i['no'] ?? ''}', en: i['en'] as String),
      ];

  /// 英語の演習(kind=english)の題。型は free(自由英作文)/ ja2en(和文英訳)/ en2ja(英文和訳)。
  /// 採点のポイント・模範解答は、採点後まで画面に出さないので、ここでは読まない。
  List<({String no, String type, String prompt, int? words, String note})>
      get englishItems => [
            if (kind == 'english')
              for (final i in content['items'] is List
                  ? content['items'] as List
                  : const [])
                if (i is Map && i['prompt'] is String)
                  (
                    no: '${i['no'] ?? ''}',
                    type: '${i['type'] ?? ''}',
                    prompt: i['prompt'] as String,
                    words:
                        i['words'] is num ? (i['words'] as num).toInt() : null,
                    note: '${i['note'] ?? ''}',
                  ),
          ];

  /// キーボードで答える題(番号と問題文)。英文和訳は英文、文章の問題は「## 」の見出しごと
  /// (見出しが無ければ全体で1題)。キーボードに向かない問題([keyboardSuited] でない)は空。
  List<({String no, String prompt})> get typedItems {
    final t = translationItems;
    if (t.isNotEmpty) return [for (final i in t) (no: i.no, prompt: i.en)];
    final e = englishItems;
    if (e.isNotEmpty) return [for (final i in e) (no: i.no, prompt: i.prompt)];
    if (!keyboardSuited) return const [];
    return splitProblems(problemsText, answers: answersText).items;
  }

  /// 文章の問題で、最初の見出しより前の説明(題名・やり方など)。
  String get typedIntro =>
      translationItems.isNotEmpty || englishItems.isNotEmpty
          ? ''
          : splitProblems(problemsText).intro;

  /// キーボードで答えるほうが便利な問題か。英語・国語・社会・情報などの文章の問題。
  /// 数学・理科(式や図を書く)、本のPDFの問題、自己採点の問題、数学・理科を含む
  /// 復習ノートは手書きにする。
  bool get keyboardSuited {
    if (translationItems.isNotEmpty || englishItems.isNotEmpty) return true;
    if (problemKey.isNotEmpty || problemsText.isEmpty || selfGrade) {
      return false;
    }
    final science = RegExp('数学|数Ⅰ|数Ⅱ|数Ⅲ|数A|数B|数C|算数|化学|物理|生物|地学|理科');
    if (kind == 'review') {
      // 復習ノートは見出しに元の教科が書いてある(「## 1.（数学・…」)。
      return !RegExp(r'^##.*', multiLine: true)
          .allMatches(problemsText)
          .any((m) => science.hasMatch(m.group(0)!));
    }
    return !science.hasMatch('$subject $title');
  }

  /// 「## 」の見出しで題に分ける(見出しが無ければ全体で1題)。[answers] があれば、
  /// 解答に無い見出し(長文の本文など)は題にせず、すぐ下の題の問題文の前に付ける。
  static ({String intro, List<({String no, String prompt})> items})
      splitProblems(String markdown, {String answers = ''}) {
    final heads = RegExp(r'^##(?!#)\s*(.+)$', multiLine: true)
        .allMatches(markdown)
        .toList();
    if (heads.isEmpty) {
      return (
        intro: '',
        items: markdown.trim().isEmpty
            ? const []
            : [(no: '答え', prompt: plainFromMarkdown(markdown).trim())],
      );
    }
    final answerKeys = {
      for (final m
          in RegExp(r'^##(?!#)\s*(.+)$', multiLine: true).allMatches(answers))
        _questionKey(m.group(1)!),
    };
    final items = <({String no, String prompt})>[];
    var carry = '';
    for (final (i, h) in heads.indexed) {
      final head = h.group(1)!.trim();
      final body = plainFromMarkdown(markdown.substring(h.end,
              i + 1 < heads.length ? heads[i + 1].start : markdown.length))
          .trim();
      if (answerKeys.isNotEmpty && !answerKeys.contains(_questionKey(head))) {
        carry =
            [carry, '【$head】', body].where((t) => t.isNotEmpty).join('\n\n');
        continue;
      }
      items.add((
        no: head,
        prompt: [carry, body].where((t) => t.isNotEmpty).join('\n\n'),
      ));
      carry = '';
    }
    return (
      intro: plainFromMarkdown(markdown.substring(0, heads.first.start)).trim(),
      items: items,
    );
  }

  /// 見出しの問題番号(「問12 【長文の空所】」→「問12」)。番号が無ければ見出しのまま。
  static String _questionKey(String head) {
    final m = RegExp(r'^(問\s*\d+)').firstMatch(head.trim());
    return m == null ? head.trim() : m.group(1)!.replaceAll(' ', '');
  }

  /// キーボードで入力して提出した訳(題の番号 → 訳)。
  Map<String, String> get typedAnswers => {
        for (final t in content['typed_answers'] is List
            ? content['typed_answers'] as List
            : const [])
          if (t is Map) '${t['no']}': '${t['text'] ?? ''}',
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

  static Box<dynamic>? get _box => AppBoxes.maybe('settings');

  StreamSubscription<void>? _external;

  /// ほかのウィンドウで変えた問題の一覧(済み・答えの追加)を読み直す。
  void watchWindows() {
    _external ??= AppBoxes.watchExternal('settings', (key) {
      if (key == _cacheKey) {
        loadCache();
      } else if (key == _answersAddedKey) {
        notifyListeners();
      }
    });
  }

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
    final today = AgendaService.today;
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

  /// キーボードで入力した答え(英文和訳の訳・構文などの答え)で提出する(手書きのページの代わり)。
  /// サーバーの grade_job.py が content.typed_answers を読んで採点する。
  Future<Assignment> submitTyped(Assignment a, Map<String, String> answers,
      {required StudyRepository repo}) async {
    final submitted = await _patch(repo, a, {
      'status': 'submitted',
      'answer_keys': const <String>[],
      'content': {
        ...a.content,
        'typed_answers': [
          for (final i in a.typedItems)
            {'no': i.no, 'text': (answers[i.no] ?? '').trim()},
        ],
      },
      'submitted_at': DateTime.now().toUtc().toIso8601String(),
    });
    unawaited(_requestGrading());
    return submitted;
  }

  /// 取り組み始めた(未着手なら取り組み中にする)。
  Future<void> markStarted(Assignment a,
      {required StudyRepository repo}) async {
    if (a.status != 'new') return;
    try {
      await _patch(repo, a, {'status': 'in_progress'});
    } catch (_) {}
  }

  // ---- ノートのAIチャットが作る問題 ----

  /// 問題の本文(「## 問N」の見出しごと)と、同じ見出しの解答。
  /// kind は既存の `daily`(今日の問題)にする。grade_job.py は kind が translation 以外なら
  /// content.problems_markdown / answers_markdown とキーボードの答え(typed_answers)で採点する。
  static ({String problems, String answers}) chatMarkdown(
      String title, List<ChatProblemDraft> problems) {
    final p = StringBuffer('# $title\n\n'
        'ノートのAIが作った問題です。答えをキーボードで入力して提出すると採点されます。\n');
    final a = StringBuffer('# $title 解答\n');
    for (final (i, q) in problems.indexed) {
      p.write('\n## 問${i + 1}\n${q.q}\n');
      a.write('\n## 問${i + 1}\n正解: ${q.answer}\n');
      if (q.explanation.isNotEmpty) a.write('解説: ${q.explanation}\n');
    }
    return (problems: p.toString(), answers: a.toString());
  }

  /// チャットで頼んだ問題を、今日の問題として1件作る(一覧・キーボードで答える画面にそのまま出る)。
  Future<ChatProblemsResult> addChatProblems({
    required String title,
    required String subject,
    required String noteId,
    required String noteTitle,
    required List<ChatProblemDraft> problems,
    required ChatEditBackend backend,
    DateTime? now,
  }) async {
    final at = now ?? DateTime.now();
    final aid =
        '${AgendaService.dateKey(at)}_chat_${at.millisecondsSinceEpoch}';
    final recordId = HomeSyncApi.recordId('a:$aid');
    final md = chatMarkdown(title, problems);
    final record = <String, Object?>{
      'assignment_id': aid,
      'kind': 'daily',
      'subject': subject,
      'title': title,
      'for_date': AgendaService.dateKey(at),
      'due': '',
      'source': {
        'chat': true,
        'note': noteId,
        'ranges': [noteTitle],
      },
      'status': 'new',
      'problem_key': '',
      'answer_key': '',
      'content': {
        'problems_markdown': md.problems,
        'answers_markdown': md.answers,
      },
      'deleted': false,
    };
    await backend.upsertAssignment(recordId, record);
    final local = Assignment.fromRecord({'id': recordId, ...record});
    if (local != null) {
      items = [local, ...items];
      unawaited(_box?.put(_cacheKey, [for (final a in items) a.toRecord()]));
      notifyListeners();
    }
    return ChatProblemsResult(
        assignmentId: aid,
        recordId: recordId,
        title: title,
        count: problems.length);
  }

  /// [addChatProblems] で作った問題を取り消す(一覧から消す)。
  Future<void> removeChatProblems(ChatProblemsResult result,
      {required ChatEditBackend backend}) async {
    await backend.upsertAssignment(result.recordId, {'deleted': true});
    items = [
      for (final a in items)
        if (a.assignmentId != result.assignmentId) a,
    ];
    unawaited(_box?.put(_cacheKey, [for (final a in items) a.toRecord()]));
    notifyListeners();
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
  static const _answersAtKey = 'assignmentAnswersAt';

  /// 解答のページがノートの何ページ目から始まるか(加えていなければ null)。
  int? answersStartPage(Assignment a) {
    final at = _box?.get(_answersAtKey);
    return at is Map && at[a.assignmentId] is int
        ? at[a.assignmentId] as int
        : null;
  }

  /// 自分で採点する問題: 解答をノートの最後に加え、「解答確認済み」にする。
  /// 解答が始まるページ(0から)を返す。
  Future<int> showAnswersForSelfGrade(
    Assignment a, {
    required StudyRepository repo,
    ImportService? importService,
    StudyDocument? into,
  }) async {
    final doc = into ?? (a.noteId.isEmpty ? null : repo.documentById(a.noteId));
    if (doc == null) throw HomeServerException('問題のノートがこの端末にありません');
    var start = answersStartPage(a);
    if (start == null || !answersAdded(a)) {
      start = doc.pages.length;
      await appendAnswers(a,
          repo: repo, importService: importService, into: doc);
      final at = _box?.get(_answersAtKey);
      await _box?.put(_answersAtKey, {
        if (at is Map) ...at,
        a.assignmentId: start,
      });
    }
    if (a.status != 'graded') {
      await _patch(repo, a, {'status': 'graded'});
    }
    return start.clamp(0, doc.pages.length - 1);
  }

  /// 解答をもうノートに加えたか(同じ解答を二重に入れないため)。
  bool answersAdded(Assignment a) {
    final added = _box?.get(_answersAddedKey);
    return added is List && added.contains(a.assignmentId);
  }

  /// 採点後に、解答のPDFを問題のノートの最後に加える。
  /// [into] は開いているノート(画面が持っているもの)。渡せばそこへ加える。
  Future<StudyDocument> appendAnswers(
    Assignment a, {
    required StudyRepository repo,
    ImportService? importService,
    StudyDocument? into,
  }) async {
    final doc = into ?? (a.noteId.isEmpty ? null : repo.documentById(a.noteId));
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
