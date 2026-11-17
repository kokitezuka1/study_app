import 'dart:math' as math;
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import '../widgets/apple_design.dart';
import 'package:provider/provider.dart';

import '../data/fsrs.dart';
import '../data/quiz_progress.dart';
import '../data/repository.dart';
import '../data/srs.dart';
import '../models/models.dart';
import '../widgets/image_note_thumb.dart';
import '../widgets/content_width.dart';
import '../widgets/page_painter.dart';
import '../widgets/sticker_visual.dart';
import '../widgets/text_note_style.dart';
import '../widgets/secretary_dock.dart';

class QuizTarget {
  QuizTarget(this.doc, this.page, this.sticker);

  final StudyDocument doc;
  final StudyPage page;
  final Sticker sticker;
}

/// 暗記モード。付箋を1枚ずつめくって4段階で自己判定し、
/// 「もう一度」だった付箋だけで再挑戦できる。判定はFSRSの忘却曲線に反映される。
/// [onAnswer] で正誤の記録方法を呼び出し側に委ねているので、
/// 単一プリント内の暗記(document_screen)にも、教科横断の「今日の復習」にも使える。
class QuizScreen extends StatefulWidget {
  const QuizScreen({
    super.key,
    required this.targets,
    required this.onAnswer,
    this.progressKey,
    this.onFinished,
  });

  /// 全部に答え終わって結果の画面になったとき(途中で閉じたときは呼ばれない)。
  final VoidCallback? onFinished;

  final List<QuizTarget> targets;

  /// あれば、進み具合をこのキーで端末内に保存し、開くとき続きから復元する。
  final String? progressKey;
  final void Function(QuizTarget target, ReviewGrade grade) onAnswer;

  @override
  State<QuizScreen> createState() => _QuizScreenState();
}

class _QuizScreenState extends State<QuizScreen> {
  late List<QuizTarget> _round;
  int _index = 0;
  bool _revealed = false;
  bool _finished = false;
  final Map<String, bool> _answers = {};
  final List<QuizTarget> _wrong = [];
  int _roundNo = 0;

  @override
  void initState() {
    super.initState();
    _round = List.of(widget.targets);
    _restore();
    if (_finished) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => widget.onFinished?.call());
    }
  }

  @override
  void dispose() {
    final key = widget.progressKey;
    if (key != null) {
      // 結果の画面から閉じたら終わり。途中ならいまの状態を残す。
      if (_finished) {
        QuizProgress.clear(key);
      } else {
        _persist();
      }
    }
    super.dispose();
  }

  void _restore() {
    final key = widget.progressKey;
    if (key == null) return;
    try {
      final restored = QuizProgress.read(key)?.resolve(widget.targets);
      if (restored == null) return;
      _round = restored.round;
      _answers.addAll(restored.answers);
      _wrong.addAll(restored.wrong);
      _index = restored.index;
      _roundNo = restored.roundNo;
      _finished = restored.finished;
      if (_finished && _wrong.isEmpty) QuizProgress.clear(key);
    } catch (_) {
      // 壊れた保存は黙って捨て、最初から始める。
      _round = List.of(widget.targets);
      _answers.clear();
      _wrong.clear();
      _index = 0;
      _roundNo = 0;
      _finished = false;
    }
  }

  void _persist() {
    final key = widget.progressKey;
    if (key == null) return;
    if (_finished && _wrong.isEmpty) {
      QuizProgress.clear(key);
      return;
    }
    QuizProgress.write(
      key,
      QuizProgress(
        round: [for (final t in _round) t.sticker.id],
        answers: Map.of(_answers),
        wrong: [for (final t in _wrong) t.sticker.id],
        index: _index,
        roundNo: _roundNo,
        savedAt: DateTime.now(),
      ),
    );
  }

  void _startRound(List<QuizTarget> targets, {required bool retry}) {
    final copy = List.of(targets);
    _roundNo = retry ? _roundNo + 1 : 0;
    setState(() {
      _round = copy;
      _index = 0;
      _revealed = false;
      _finished = false;
      _answers.clear();
      _wrong.clear();
    });
    _persist();
  }

  void _answer(ReviewGrade grade) {
    final target = _round[_index];
    widget.onAnswer(target, grade);
    _answers[target.sticker.id] = grade.recalled;
    if (!grade.recalled) _wrong.add(target);
    setState(() {
      // 好きな付箋から答えられるので、順送りではなく「次の未回答」を探す。
      final next = _nextUnanswered(_index + 1);
      if (next == null) {
        _finished = true;
        widget.onFinished?.call();
      } else {
        _index = next;
        _revealed = false;
      }
    });
    _persist();
  }

  /// [from]から巡回して次の未回答ターゲットの位置を返す。全て回答済みならnull。
  int? _nextUnanswered(int from) {
    for (var i = 0; i < _round.length; i++) {
      final idx = (from + i) % _round.length;
      if (!_answers.containsKey(_round[idx].sticker.id)) return idx;
    }
    return null;
  }

  /// 付箋のタップ操作。未回答の付箋ならどれでも、タップでめくって
  /// 出題対象にし、めくれている付箋をもう一度タップすると×として記録する。
  void _onTapSticker(Sticker sticker) {
    final idx = _round.indexWhere((t) => t.sticker.id == sticker.id);
    if (idx < 0 || _answers.containsKey(sticker.id)) return;
    if (idx == _index && _revealed) {
      _answer(ReviewGrade.again);
      return;
    }
    setState(() {
      _index = idx;
      _revealed = true;
    });
  }

  String _labelOf(QuizTarget t) {
    if (t.sticker.label.isNotEmpty) return t.sticker.label;
    final n = t.page.stickers.indexOf(t.sticker) + 1;
    return '付箋 $n';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('暗記モード'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.pop(context, _finished),
        ),
      ),
      body: ContentWidth(child: _finished ? _resultView() : _quizView()),
    );
  }

  Widget _quizView() {
    final target = _round[_index];
    return Column(
      children: [
        LinearProgressIndicator(
          value: _answers.length / _round.length,
          minHeight: 5,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Row(
            children: [
              Text(
                  '${(_answers.length + 1).clamp(1, _round.length)}'
                  ' / ${_round.length}',
                  style: Theme.of(context).textTheme.titleMedium),
              const Spacer(),
              if (_wrong.isNotEmpty)
                Text('× ${_wrong.length}',
                    style: TextStyle(
                        color: AppleDesign.red,
                        fontWeight: FontWeight.w600)),
            ],
          ),
        ),
        Expanded(
          child: _QuizPageView(
            key: ValueKey(target.page.id),
            page: target.page,
            current: target.sticker,
            revealed: _revealed,
            answers: _answers,
            roundIds: {for (final t in _round) t.sticker.id},
            onTapSticker: _onTapSticker,
          ),
        ),
        SecretaryLift(
            child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: !_revealed
                ? SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: () => setState(() => _revealed = true),
                      icon: const Icon(Icons.visibility),
                      label: const Text('めくって確認する'),
                      style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16)),
                    ),
                  )
                : _gradeButtons(target.sticker),
          ),
        )),
      ],
    );
  }

  /// 4段階の自己判定ボタン。各ボタンに、選んだ場合の次の復習日を表示する。
  Widget _gradeButtons(Sticker sticker) {
    final preview = previewSrs(sticker, DateTime.now());
    final colors = {
      ReviewGrade.again: AppleDesign.red,
      ReviewGrade.hard: AppleDesign.orange,
      ReviewGrade.good: AppleDesign.green,
      ReviewGrade.easy: Colors.blue.shade700,
    };
    return Row(
      children: [
        for (final grade in ReviewGrade.values) ...[
          if (grade != ReviewGrade.again) const SizedBox(width: 8),
          Expanded(
            child: FilledButton(
              onPressed: () => _answer(grade),
              style: FilledButton.styleFrom(
                backgroundColor: colors[grade],
                padding: const EdgeInsets.symmetric(vertical: 10),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(grade.label,
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Text(
                    formatReviewInterval(preview[grade]!),
                    style: const TextStyle(fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _resultView() {
    final total = _round.length;
    final correct = total - _wrong.length;
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _wrong.isEmpty ? Icons.emoji_events : Icons.flag,
              size: 72,
              color: _wrong.isEmpty
                  ? Colors.amber.shade600
                  : theme.colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text(
              _wrong.isEmpty ? '全問クリア!' : 'おつかれさま!',
              style: theme.textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text('○ $correct / $total',
                style: theme.textTheme.headlineMedium
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 16),
            if (_wrong.isNotEmpty) ...[
              Text('間違えたところ', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  for (final t in _wrong)
                    Chip(
                      label: Text(_labelOf(t)),
                      backgroundColor: AppleDesign.red.withValues(alpha: 0.12),
                      side: BorderSide(color: AppleDesign.red.withValues(alpha: 0.4)),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 24),
            if (_wrong.isNotEmpty)
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => _startRound(_wrong, retry: true),
                  icon: const Icon(Icons.replay),
                  label: Text('間違えた付箋だけもう一度 (${_wrong.length}枚)'),
                  style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16)),
                ),
              ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () => _startRound(widget.targets, retry: false),
                style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16)),
                child: const Text('最初からもう一度'),
              ),
            ),
            const SizedBox(height: 10),
            TextButton(
              onPressed: () => Navigator.pop(context, _finished),
              child: const Text('終了する'),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuizPageView extends StatefulWidget {
  const _QuizPageView({
    super.key,
    required this.page,
    required this.current,
    required this.revealed,
    required this.answers,
    required this.roundIds,
    required this.onTapSticker,
  });

  final StudyPage page;
  final Sticker current;
  final bool revealed;
  final Map<String, bool> answers;
  final Set<String> roundIds;
  final ValueChanged<Sticker> onTapSticker;

  @override
  State<_QuizPageView> createState() => _QuizPageViewState();
}

class _QuizPageViewState extends State<_QuizPageView> {
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = context.read<StudyRepository>();
    try {
      final img = await repo.uiImage(widget.page.imageKey);
      if (!mounted) {
        img.dispose();
        return;
      }
      setState(() => _image = img);
    } catch (_) {
      // 欠損画像はローディング表示のままにし、暗記画面自体は落とさない。
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return LayoutBuilder(builder: (context, constraints) {
      final sx = constraints.maxWidth / widget.page.imageWidth;
      final sy = constraints.maxHeight / widget.page.imageHeight;
      final scale = sx < sy ? sx : sy;
      final fw = widget.page.imageWidth * scale;
      final fh = widget.page.imageHeight * scale;

      return InteractiveViewer(
        maxScale: 6,
        child: Center(
          child: SizedBox(
            width: fw,
            height: fh,
            child: Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: PagePainter(
                      image: image,
                      strokes: const [],
                    ),
                  ),
                ),
                // 重ね順: 背景 → 画像 → 手書き → テキスト
                for (final i in widget.page.imageNotes)
                  _imageNoteOverlay(i, scale),
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: PagePainter(
                        image: image,
                        strokes: widget.page.strokes,
                        drawImage: false,
                      ),
                    ),
                  ),
                ),
                for (final t in widget.page.textNotes)
                  _textNoteOverlay(t, scale),
                for (final (i, s) in widget.page.stickers.indexed)
                  _stickerOverlay(s, i, scale),
              ],
            ),
          ),
        ),
      );
    });
  }

  Widget _imageNoteOverlay(ImageNote note, double scale) {
    final r = Rect.fromLTWH(
      note.rect.left * scale,
      note.rect.top * scale,
      note.rect.width * scale,
      note.rect.height * scale,
    );
    return Positioned.fromRect(
      rect: r,
      child: IgnorePointer(
        child: Transform.rotate(
          angle: note.rotation * math.pi / 180,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: ImageNoteThumb(imageKey: note.imageKey),
          ),
        ),
      ),
    );
  }

  Widget _textNoteOverlay(TextNote t, double scale) {
    final r = Rect.fromLTWH(
      t.rect.left * scale,
      t.rect.top * scale,
      t.rect.width * scale,
      t.rect.height * scale,
    );
    return Positioned.fromRect(
      rect: r,
      child: IgnorePointer(
        child: Transform.rotate(
          angle: t.rotation * math.pi / 180,
          child: Container(
            padding: EdgeInsets.all(t.padding * scale),
            decoration: t.fillDecoration(scale),
            foregroundDecoration: t.borderDecoration(scale),
            child: SizedBox(
              width: double.infinity,
              child: Text(
                t.text,
                textAlign: t.textAlign,
                style: t.style(scale),
                strutStyle: t.strut(scale),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 暗記マーカーでなぞった付箋。四角形の付箋と同じ状態の流れで、形だけ違う。
  Widget _markerOverlay(Sticker s, double scale) {
    final r = Rect.fromLTWH(
      s.rect.left * scale,
      s.rect.top * scale,
      s.rect.width * scale,
      s.rect.height * scale,
    );
    final primary = Theme.of(context).colorScheme.primary;
    final isCurrent = s.id == widget.current.id;
    final answered = widget.answers.containsKey(s.id);
    final inRound = widget.roundIds.contains(s.id);
    final StickerLook look;
    Color? glow;
    Widget? badge;
    if (isCurrent && widget.revealed) {
      look = StickerLook.revealed;
      glow = primary.withValues(alpha: 0.30);
    } else if (isCurrent) {
      look = StickerLook.hidden;
      glow = primary.withValues(alpha: 0.65);
    } else if (answered) {
      look = StickerLook.faint;
      final ok = widget.answers[s.id]!;
      badge = Icon(
        ok ? Icons.circle_outlined : Icons.close,
        size: 14,
        color: ok ? AppleDesign.green : AppleDesign.red,
      );
    } else if (!inRound) {
      look = StickerLook.faint;
    } else {
      look = StickerLook.hidden;
    }
    final child = CustomPaint(
      painter: StickerMaskPainter(
        sticker: s,
        scale: scale,
        look: look,
        imageSize: Size(widget.page.imageWidth, widget.page.imageHeight),
        glowColor: glow,
      ),
      child: badge == null
          ? null
          : Align(alignment: Alignment.topRight, child: badge),
    );
    return Positioned.fromRect(
      rect: r,
      child: inRound && !answered
          ? GestureDetector(onTap: () => widget.onTapSticker(s), child: child)
          : IgnorePointer(child: child),
    );
  }

  Widget _stickerOverlay(Sticker s, int index, double scale) {
    if (s.isMarker) return _markerOverlay(s, scale);
    final r = Rect.fromLTWH(
      s.rect.left * scale,
      s.rect.top * scale,
      s.rect.width * scale,
      s.rect.height * scale,
    );
    final theme = Theme.of(context);
    final isCurrent = s.id == widget.current.id;
    final answered = widget.answers.containsKey(s.id);
    final inRound = widget.roundIds.contains(s.id);
    final color = Color(s.color);
    // 付箋名が隠した答えと同じでも、クイズ中は絶対に表示しない。
    final labelText = '${index + 1}';

    Widget child;
    if (isCurrent && widget.revealed) {
      // めくった状態: 中身が見える
      child = Container(
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: theme.colorScheme.primary, width: 3),
        ),
      );
    } else if (isCurrent) {
      // いま解く付箋: 隠れている+目立つ枠(影で強調して他と見分けやすくする)
      child = Container(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: theme.colorScheme.primary, width: 3),
          boxShadow: [
            BoxShadow(
              color: theme.colorScheme.primary.withValues(alpha: 0.55),
              blurRadius: 10,
              spreadRadius: 1,
            ),
          ],
        ),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.touch_app,
                      size: 18, color: Color(0xAA000000)),
                  const SizedBox(width: 4),
                  Text(
                    labelText,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xCC000000),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } else if (answered) {
      // 回答済み: 中身が見える+結果アイコン
      final ok = widget.answers[s.id]!;
      child = Container(
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: ok ? AppleDesign.green : AppleDesign.red,
            width: 2,
          ),
        ),
        child: Align(
          alignment: Alignment.topRight,
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: Icon(
              ok ? Icons.circle_outlined : Icons.close,
              size: 14,
              color: ok ? AppleDesign.green : AppleDesign.red,
            ),
          ),
        ),
      );
    } else if (!inRound) {
      // このラウンド対象外(=前回正解済みで「間違えた付箋だけ」から除外された付箋):
      // 剥がした状態にして中身を見せる。
      child = Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: color.withValues(alpha: 0.45), width: 1.5),
        ),
        child: Align(
          alignment: Alignment.topRight,
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: Icon(
              Icons.check_circle,
              size: 14,
              color: AppleDesign.green.withValues(alpha: 0.75),
            ),
          ),
        ),
      );
    } else {
      // 未回答(このラウンド内でこの後出る): 隠れたまま
      child = Container(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Text(
                labelText,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0x99000000),
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (s.hints.isNotEmpty) {
      // 付箋の上に書いたヒントは、隠れていても見えるように重ねる。
      child = Stack(
        fit: StackFit.expand,
        children: [
          child,
          CustomPaint(
            painter: StickerMaskPainter(
              sticker: s,
              scale: scale,
              look: StickerLook.hidden,
              imageSize: Size(widget.page.imageWidth, widget.page.imageHeight),
              paintMask: false,
            ),
          ),
        ],
      );
    }

    // 未回答でラウンド対象の付箋はどれでもタップできる
    // (タップでめくる → めくれた状態でもう一度タップすると「もう一度」として記録)。
    Widget positioned;
    if (inRound && !answered) {
      positioned = GestureDetector(
        onTap: () => widget.onTapSticker(s),
        child: child,
      );
    } else {
      positioned = IgnorePointer(child: child);
    }

    return Positioned.fromRect(rect: r, child: positioned);
  }
}
