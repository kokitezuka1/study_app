import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';

import '../models/models.dart';
import 'ai_image_cache.dart';
import 'home_server.dart';
import 'repository.dart';
import 'weak_points.dart';

/// 記述問題の採点結果(0-100点+添削コメント)。
class AiGradingResult {
  AiGradingResult(this.score, this.feedback);

  final int score;
  final String feedback;
}

/// 自宅サーバーの Claude(Claude Code のサブスクリプション)で、要約・問題作成・
/// 採点・質問への回答・文字の書き出しを行う。
///
/// サーバーの `/ai/generate` に、依頼文とページ画像(長辺1568pxのJPEG)を送る。
class ClaudeService {
  ClaudeService([HomeServerConfig? config])
      : config = config ?? HomeServerConfig.load();

  final HomeServerConfig config;

  /// 1ページ分の画像から書かれている文字を全て抽出する。
  /// 全文検索のインデックス作成に使う。抽出できなければnull。
  Future<String?> extractPageText(Uint8List imageBytes) async {
    final text = await _ask(
      light: true,
      'この画像に書かれている文字(印刷・手書きの両方)を、読む順に全て書き出してください。'
      '説明や前置きは不要で、書かれている文字だけを出力してください。',
      images: [imageBytes],
    );
    final trimmed = text.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// 目次づくり: 文字だけの依頼(画像なし)を自宅サーバーの `/ai/generate` に送り、返事の文章を返す
  /// (本人のサブスクリプション。従量課金のAPIは使わない)。JSONの読み取りは呼ぶ側
  /// ([TocService.parseAi])で行い、壊れていれば規則の目次に戻す。
  Future<String> generateToc(String prompt) => _ask(
        prompt,
        fast: true,
        json: true,
        schema:
            '{"chapters": [{"title": "章の題", "level": 1, "page": 1, "summary": "1行の要約"}]}',
        timeout: const Duration(minutes: 4),
      );

  /// 画像内の語句の位置(左上原点・0〜1の正規化矩形)。見つからなければnull。
  Future<Rect?> locateTerm(Uint8List imageBytes, String term) async {
    final json = await _askJson(
      fast: true,
      '画像内の「$term」という語句を探し、その文字だけを囲む最も正確な矩形を返してください。'
      '座標は画像左上を(0,0)、右下を(1,1)とする0〜1の小数です。'
      '見つからない場合は found を false にしてください。',
      images: [imageBytes],
      schema:
          '{"found": true, "left": 0.1, "top": 0.2, "width": 0.1, "height": 0.03}',
    );
    if (json['found'] == false) return null;
    final left = (json['left'] as num?)?.toDouble();
    final top = (json['top'] as num?)?.toDouble();
    final width = (json['width'] as num?)?.toDouble();
    final height = (json['height'] as num?)?.toDouble();
    if (left == null || top == null || width == null || height == null) {
      return null;
    }
    if (width <= 0.002 || height <= 0.002 || left >= 1 || top >= 1) return null;
    final l = left.clamp(0.0, 1.0);
    final t = top.clamp(0.0, 1.0);
    return Rect.fromLTWH(
        l, t, width.clamp(0.0, 1.0 - l), height.clamp(0.0, 1.0 - t));
  }

  /// 対象ページの写真を読み取り、記述式(自由記述)の問題を生成する。
  /// 付箋の正誤には依存せず、指定した任意のページを対象にできる。
  Future<AiWrittenBatch?> generateWrittenQuestions(
    StudyDocument doc,
    StudyRepository repo, {
    required List<StudyPage> pages,
    int count = 5,
  }) async {
    final bytesList = await AiImageCache.instance.imagesFor(pages, repo);
    if (bytesList.isEmpty) return null;

    final prompt = StringBuffer()
      ..writeln(
          '暗記プリント「${doc.title}」(${doc.subject.isEmpty ? "教科未設定" : doc.subject})'
          'の添付画像の内容を読み取り、学習者向けの記述式(自由記述)の問題を$count問作成してください。')
      ..writeln('選択肢は作らないでください。用語を答えさせる問題だけでなく、'
          '理由や説明を求める問題も混ぜてください。')
      ..writeln('各問題には模範解答と、採点時に確認すべき要点(2〜4個)も付けてください。')
      ..writeln('画像に書かれていない内容を問う問題は作らないでください。');

    final json = await _askJson(
      fast: true,
      prompt.toString(),
      images: bytesList,
      schema: '{"questions": [{"question": "問題文", "modelAnswer": "模範解答", '
          '"rubric": ["要点1", "要点2"]}]}',
      timeout: const Duration(minutes: 6),
    );
    final items = (json['questions'] as List? ?? [])
        .whereType<Map>()
        .map((e) => AiWrittenItem.fromAiJson(e.cast<String, dynamic>()))
        .where((it) => it.question.isNotEmpty && it.modelAnswer.isNotEmpty)
        .toList();
    if (items.isEmpty) return null;
    return AiWrittenBatch(id: newId(), createdAt: DateTime.now(), items: items);
  }

  /// 記述問題の解答を添削する。生成時に模範解答/採点ポイントへ写真の内容を
  /// 落とし込み済みのため、採点はテキストのみで行う。
  Future<AiGradingResult?> gradeWrittenAnswer({
    required String question,
    required String modelAnswer,
    List<String> rubric = const [],
    required String userAnswer,
  }) async {
    final prompt = StringBuffer()
      ..writeln('あなたは採点者です。次の問題・模範解答・採点ポイントをもとに、'
          '生徒の解答を100点満点で採点し、先生が赤ペンを入れるように具体的な'
          '添削コメントを日本語で書いてください(合っている点・誤り・不足点)。')
      ..writeln('表現が模範解答と違っても、意味が合っていれば正解として扱ってください。')
      ..writeln('問題: $question')
      ..writeln('模範解答: $modelAnswer');
    if (rubric.isNotEmpty) {
      prompt.writeln('採点ポイント: ${rubric.join(" / ")}');
    }
    prompt.writeln('生徒の解答: $userAnswer');

    final json = await _askJson(
      prompt.toString(),
      schema: '{"score": 0から100の整数, "feedback": "添削コメント"}',
    );
    final score = ((json['score'] as num?)?.toInt() ?? 0).clamp(0, 100);
    final feedback = json['feedback'] as String? ?? '';
    return AiGradingResult(score, feedback);
  }

  /// 付箋の苦手ポイント(画像)と、過去に生成したAI問題のうち間違えた実績がある
  /// ものの両方を材料に、新しい4択問題を生成して1つの [AiQuizBatch] として返す。
  Future<AiQuizBatch?> generateQuizFromWeakPoints(
      StudyDocument doc, StudyRepository repo) async {
    final weakPages = await collectWeakPages(doc, repo);
    final history = doc.aiQuizBatches.expand((b) => b.items).toList();
    final weakAiItems = history.where((it) => it.wrongCount > 0).toList();
    if (weakPages.isEmpty && weakAiItems.isEmpty) return null;

    final intro =
        '暗記プリント「${doc.title}」(${doc.subject.isEmpty ? "教科未設定" : doc.subject})'
        'について、学習者向けの4択問題を5問作成してください。';
    final prompt = _buildQuizPrompt(
      intro: intro,
      hasImages: weakPages.isNotEmpty,
      weakAiItems: weakAiItems,
      difficultyHint: _difficultyHint(history),
    );

    final items =
        await _generateQuiz(prompt, [for (final w in weakPages) w.bytes]);
    if (items.isEmpty) return null;
    return AiQuizBatch(id: newId(), createdAt: DateTime.now(), items: items);
  }

  /// 同じグループに属する複数プリントを横断して、苦手ポイントをまとめた
  /// 4択問題を生成する。[previousBatches] は同グループの過去のAI問題セット
  /// (正答率の把握・難易度調整に使う)。
  Future<GroupQuizBatch?> generateQuizForGroup(
    String group,
    List<StudyDocument> docs,
    StudyRepository repo, {
    List<GroupQuizBatch> previousBatches = const [],
  }) async {
    final weakPages = <WeakPage>[];
    for (final doc in docs) {
      weakPages.addAll(await collectWeakPages(doc, repo));
    }
    final history = [
      for (final doc in docs) ...doc.aiQuizBatches.expand((b) => b.items),
      for (final batch in previousBatches) ...batch.items,
    ];
    final weakAiItems = history.where((it) => it.wrongCount > 0).toList();
    if (weakPages.isEmpty && weakAiItems.isEmpty) return null;

    final intro = 'グループ「$group」に含まれる複数のプリントの内容を横断して、'
        '学習者向けの4択問題を8問作成してください。';
    final prompt = _buildQuizPrompt(
      intro: intro,
      hasImages: weakPages.isNotEmpty,
      weakAiItems: weakAiItems,
      difficultyHint: _difficultyHint(history),
    );

    final items = await _generateQuiz(
        prompt, [for (final w in weakPages.take(_maxImages)) w.bytes]);
    if (items.isEmpty) return null;
    return GroupQuizBatch(
        id: newId(), group: group, createdAt: DateTime.now(), items: items);
  }

  String _buildQuizPrompt({
    required String intro,
    required bool hasImages,
    required List<AiQuizItem> weakAiItems,
    required String difficultyHint,
  }) {
    final prompt = StringBuffer()
      ..writeln(intro)
      ..writeln('各問題には選択肢を4つ用意し、そのうち1つだけが正解になるようにしてください。'
          '紛らわしいが明確に誤りと言える選択肢にし、正解の位置は問題ごとにばらつかせてください。');

    if (hasImages) {
      prompt.writeln('添付の画像は、暗記マーカー・付箋(隠して覚える範囲)のうち特に間違えた回数が'
          '多い箇所を含むプリントです。画像を見て隠されている内容を読み取り、同じ範囲を対象にした'
          '類似問題を作成してください。');
    }
    if (weakAiItems.isNotEmpty) {
      prompt.writeln('また、以前AIが作成した類似問題のうち、次の問題は正答率が低く苦手な分野です。'
          '同じ分野を重点的に、ただし文章や選択肢が重複しないよう新しい問題を作成してください:');
      for (final it in weakAiItems.take(10)) {
        final answer = it.correctIndex < it.choices.length
            ? it.choices[it.correctIndex]
            : '';
        prompt.writeln('- 問題: ${it.question} / 正解: $answer');
      }
    }
    if (difficultyHint.isNotEmpty) {
      prompt.writeln(difficultyHint);
    }
    return prompt.toString();
  }

  /// 過去のAI問題の正答率から、難易度調整のヒント文を作る。
  /// データが少なすぎる場合は調整しない(空文字を返す)。
  String _difficultyHint(Iterable<AiQuizItem> history) {
    final total = history.fold<int>(
        0, (sum, it) => sum + it.correctCount + it.wrongCount);
    if (total < 5) return '';
    final correct = history.fold<int>(0, (sum, it) => sum + it.correctCount);
    final rate = correct / total;
    if (rate >= 0.8) {
      return 'これまでの正答率が高い(直近$total問中${(rate * 100).round()}%正解)ので、'
          '応用的でやや難しい問題を増やしてください。';
    }
    if (rate <= 0.4) {
      return 'これまでの正答率が低い(直近$total問中${(rate * 100).round()}%正解)ので、'
          '基礎に立ち返った易しい問題を中心にしてください。';
    }
    return '';
  }

  Future<List<AiQuizItem>> _generateQuiz(
      String prompt, List<Uint8List> images) async {
    final json = await _askJson(
      fast: true,
      prompt,
      images: images,
      schema: '{"quizzes": [{"question": "問題文", "choices": ["選択肢1", "選択肢2", '
          '"選択肢3", "選択肢4"], "correctIndex": 正解の0始まりの番号, "explanation": "解説"}]}',
      timeout: const Duration(minutes: 6),
    );
    return (json['quizzes'] as List? ?? [])
        .whereType<Map>()
        .map((e) => AiQuizItem.fromAiJson(e.cast<String, dynamic>()))
        .where((item) => item.question.isNotEmpty && item.choices.length >= 2)
        .toList();
  }

  /// 現在ページまたは全ページを読み取り、Markdown形式の学習ガイド(要約)を作る。
  Future<StudyGuide?> generateStudyGuide(
    StudyDocument doc,
    StudyRepository repo, {
    StudyGuideScope scope = StudyGuideScope.document,
    int? pageIndex,
  }) async {
    if (doc.pages.isEmpty) return null;
    final selectedPageIndex =
        (pageIndex ?? 0).clamp(0, doc.pages.length - 1).toInt();
    final targetPages = scope == StudyGuideScope.page
        ? [doc.pages[selectedPageIndex]]
        : doc.pages.take(_maxImages).toList();
    final bytesList = await AiImageCache.instance.imagesFor(targetPages, repo);
    if (bytesList.isEmpty) return null;

    final targetDescription = scope == StudyGuideScope.page
        ? '${selectedPageIndex + 1}ページ目だけ'
        : '全${targetPages.length}ページ';
    final prompt = StringBuffer()
      ..writeln(
          '暗記プリント「${doc.title}」(${doc.subject.isEmpty ? "教科未設定" : doc.subject})'
          'の$targetDescriptionの添付画像(印刷と手書きの書き込み)を読み取り、'
          '学習者向けの学習ガイドをMarkdown形式で作成してください。')
      ..writeln('構成: 見出し付きの要点まとめ、重要な用語の説明、想定される質問と答え(FAQ)を含めてください。')
      ..writeln('手書きで書き込まれた答えや強調は、試験で問われやすい重要事項として扱ってください。')
      ..writeln(scope == StudyGuideScope.page
          ? 'このページだけに書かれている内容を対象にしてください。'
          : 'ページをまたぐ関連事項をまとめ、必要に応じて参照ページ番号も示してください。')
      ..writeln('画像に書かれていないことを付け足す場合は、補足だと分かるように書いてください。')
      ..writeln('前置きや後書きの雑談は不要で、Markdown本文だけを返してください。');

    final text = await _ask(
      fast: true,
      prompt.toString(),
      images: bytesList,
      timeout: const Duration(minutes: 10),
    );
    if (text.trim().isEmpty) return null;
    return StudyGuide(
      id: newId(),
      content: text.trim(),
      createdAt: DateTime.now(),
      scope: scope,
      pageIndex: scope == StudyGuideScope.page ? selectedPageIndex : null,
    );
  }

  /// 質問モードで「アプリを操作する依頼」が来たとき、編集モードへ回すための指示。
  static const String _editRedirect =
      '例外: 生徒がアプリの操作を頼んだ場合(ノートの文字の追加・直し・削除、ページの追加・削除・移動・複製、'
      'ノート名の変更、付箋やマーカーの追加、暗記カードや問題の追加)は、説明も断りもせず、'
      '「[[EDIT]]」とだけ返してください(それ以外は何も書かない)。';

  /// ドキュメントの内容について1問質問し、返答を得る(出典付きチャット)。
  /// [history]は保存済みの会話履歴(画像は含まない)。
  ///
  /// 速さのため: 回答は書かれていく途中から [onDelta](それまでの全文)で渡す。家のサーバーは
  /// 同じノートの会話を覚えているので、2問目からは画像を送らずに続きとして聞く(サーバーが
  /// 覚えていなければ、画像と履歴をつけて送り直す)。ページ画像は一度作ったものを使い回す。
  Future<String?> askAboutDocument({
    required StudyDocument doc,
    required StudyRepository repo,
    required List<ChatMessage> history,
    required String question,
    void Function(String partial)? onDelta,
  }) async {
    if (!config.hasAi) {
      throw HomeServerException('自宅サーバー(URLと合言葉)を設定してください');
    }
    final pages = doc.pages.take(_maxImages).toList();
    final session = 'doc:${doc.id}:'
        '${sha1Short([for (final p in pages) p.imageKey].join(','))}';
    final prompt = '添付画像は暗記プリント「${doc.title}」の各ページの写真です(1枚目がページ1、'
        '2枚目がページ2、という順番)。この内容にもとづいて、生徒からの質問に日本語で答えてください。'
        '答えの根拠になったページ番号を必ず文中に「(2ページ目より)」のように明記してください。'
        '画像に写っていないことは推測で答えず、分からないと正直に答えてください。\n'
        '$_editRedirect\n\n'
        '質問: $question';
    final followup = '$question\n\n(前と同じプリントについて。根拠のページ番号を「(2ページ目より)」のように明記する。'
        '$_editRedirect)';
    final client = HomeServerClient(config);
    final buffer = StringBuffer();
    String? finalText;
    String? error;

    Future<HomeResponse> send(bool withImages) async {
      final images = withImages
          ? await AiImageCache.instance.imagesFor(pages, repo)
          : const <Uint8List>[];
      buffer.clear();
      return client.postStream(
        '/ai/generate',
        {
          'prompt': prompt,
          'followup': followup,
          'session': session,
          'stream': true,
          // 短いシステム指示・道具なしで呼ぶ(毎回の前置き約2万トークンを読ませない)。
          'lean': true,
          if (withImages) 'fresh': true,
          'images': [
            for (final jpeg in images)
              {'mediaType': 'image/jpeg', 'data': base64Encode(jpeg)},
          ],
          if (withImages && history.isNotEmpty)
            'history': [
              for (final m in history) {'role': m.role, 'text': m.text},
            ],
          'timeout': 300,
        },
        onEvent: (event) {
          final delta = event['delta'];
          if (delta is String && delta.isNotEmpty) {
            buffer.write(delta);
            onDelta?.call(buffer.toString());
          }
          if (event['done'] == true) finalText = event['text'] as String?;
          if (event['error'] is String) error = event['error'] as String;
        },
        timeout: const Duration(minutes: 5, seconds: 30),
      );
    }

    var response = await send(history.isEmpty);
    if (response.statusCode == 409) response = await send(true);
    if (response.statusCode >= 400) {
      throw HomeServerException(response.json['error']?.toString() ??
          'AIの呼び出しに失敗しました(${response.statusCode})');
    }
    if (error != null) throw HomeServerException(error!);
    final text = (finalText ?? buffer.toString()).trim();
    return text.isEmpty ? null : text;
  }

  /// 授業などの録音の文字起こしを、勉強に使える要約(Markdown)にする。
  /// [transcript] は「[12:34] 話した内容」の行が並んだもの。
  Future<String> summarizeRecording({
    required String transcript,
    String noteTitle = '',
  }) async {
    final answer = await _ask(
      '次は${noteTitle.isEmpty ? '授業' : '「$noteTitle」の授業'}を録音して、端末で自動的に'
      '文字起こししたものです。音声認識の誤り(同音異義語・聞き取りミス)を含むので、'
      '文脈から明らかなものは正しく直して読んでください。話されていないことは足さないでください。\n'
      '生徒が復習に使えるよう、次の見出しのMarkdownで日本語でまとめてください。前置きは不要です。\n'
      '## 要点\n大事なことを3〜7個の箇条書きで。\n'
      '## くわしいまとめ\n話の流れに沿って小見出しを付け、各小見出しの後ろに話された時刻を'
      '[12:34] の形で添える。\n'
      '## 大事な用語\n用語と短い説明。\n'
      '## 先生が強調したこと\n「テストに出る」「大事」などと言っていた点。なければこの見出しは省く。\n'
      '## 確認問題\n3問。それぞれの下に答えを書く。\n\n'
      '文字起こし:\n$transcript',
      timeout: const Duration(minutes: 10),
    );
    return answer.trim();
  }

  /// 文章を翻訳する。[to] は「英語」「日本語」など。
  Future<String> translateText(String text, {required String to}) async {
    final answer = await _ask(
      light: true,
      '次の文章を$toに翻訳してください。専門用語は正確に訳し、必要なら( )で原語を添えてください。'
      '訳文だけを出力してください。\n\n$text',
      timeout: const Duration(minutes: 3),
    );
    return answer.trim();
  }

  /// ページの画像(と読み取った文字)を見て、内容を翻訳する。
  Future<String> translatePage(
    Uint8List image, {
    required String to,
    String ocrText = '',
  }) async {
    final answer = await _ask(
      light: true,
      '添付のノート・プリントの内容(印刷と手書き)を$toに翻訳してください。'
      '見出しや箇条書きの構造はMarkdownで保ってください。前置きは不要です。'
      '${ocrText.isEmpty ? '' : '\n\n参考: 端末で読み取った文字(誤りを含むことがあります)\n$ocrText'}',
      images: [image],
      timeout: const Duration(minutes: 5),
    );
    return answer.trim();
  }

  // ---- 通信 ----

  /// 1回の依頼で送る画像の上限(サーバー側も40枚まで)。
  static const _maxImages = 30;

  /// [fast] のときは速いモデル(sonnet)を使う(問題づくり・学習ガイドなど)。
  /// [light] のときは軽いモデル(haiku)を使う(翻訳・文字の書き出しなど、考えることが少ない作業)。
  Future<String> _ask(
    String prompt, {
    bool fast = false,
    bool light = false,
    List<Uint8List> images = const [],
    List<Map<String, String>> history = const [],
    bool json = false,
    String schema = '',
    Duration timeout = const Duration(minutes: 3),
  }) async {
    if (!config.hasAi) {
      throw HomeServerException('自宅サーバー(URLと合言葉)を設定してください');
    }
    final encoded = await prepareImagesForAi(images.take(_maxImages).toList());
    final response = await HomeServerClient(config).postJson(
      '/ai/generate',
      {
        'prompt': prompt,
        'images': [
          for (final jpeg in encoded)
            {'mediaType': 'image/jpeg', 'data': base64Encode(jpeg)},
        ],
        if (history.isNotEmpty) 'history': history,
        if (json) 'json': true,
        if (schema.isNotEmpty) 'schema': schema,
        if (light) 'model': 'haiku' else if (fast) 'model': 'sonnet',
        'timeout': timeout.inSeconds,
      },
      timeout: timeout + const Duration(seconds: 30),
    );
    return response['text'] as String? ?? '';
  }

  Future<Map<String, dynamic>> _askJson(
    String prompt, {
    bool fast = false,
    List<Uint8List> images = const [],
    required String schema,
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final text = await _ask(prompt,
        fast: fast,
        images: images,
        json: true,
        schema: schema,
        timeout: timeout);
    return parseJsonObject(text);
  }

  /// 回答の中からJSONオブジェクトを取り出す(前後の文章やコードブロックは無視)。
  @visibleForTesting
  static Map<String, dynamic> parseJsonObject(String text) {
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start < 0 || end <= start) {
      throw HomeServerException('Claudeの回答を読み取れませんでした');
    }
    try {
      return (jsonDecode(text.substring(start, end + 1)) as Map)
          .cast<String, dynamic>();
    } on FormatException {
      throw HomeServerException('Claudeの回答を読み取れませんでした');
    }
  }
}

/// 画像を長辺1568px以内のJPEGにそろえる(縮小は OS のデコーダー、JPEG にするのは別スレッド)。
Future<List<Uint8List>> prepareImagesForAi(List<Uint8List> images) async {
  final prepared = await Future.wait(images.map(AiImageCache.prepare));
  return [
    for (final p in prepared)
      if (p != null) p
  ];
}

/// 文字列の短い指紋(会話の鍵に使う)。
String sha1Short(String text) =>
    sha1.convert(utf8.encode(text)).toString().substring(0, 12);
