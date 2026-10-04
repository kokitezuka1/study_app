import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/streak_service.dart';
import '../models/models.dart';
import '../widgets/ai_quiz_result_view.dart';
import '../widgets/dots_indicator.dart';
import '../widgets/apple_design.dart';

/// AIが生成した類似問題を4択クイズ形式で学習する画面。
/// フラッシュカード形式は ai_flashcard_screen.dart の AiFlashcardScreen に分離している。
/// 解答結果の保存方法は[onAnswer]で呼び出し側に委ねているので、
/// 単一プリント(document_screen)にも、教科横断のグループ問題にも使える。
class AiQuizScreen extends StatefulWidget {
  const AiQuizScreen({super.key, required this.items, required this.onAnswer});

  final List<AiQuizItem> items;
  final void Function(AiQuizItem item, bool correct) onAnswer;

  @override
  State<AiQuizScreen> createState() => _AiQuizScreenState();
}

class _AiQuizScreenState extends State<AiQuizScreen> {
  late final PageController _pageController;
  late List<AiQuizItem> _round;
  final Map<String, bool> _answered = {};
  final List<AiQuizItem> _wrong = [];
  int _index = 0;
  bool _finished = false;
  Timer? _studyTimer;

  @override
  void initState() {
    super.initState();
    _round = List.of(widget.items);
    _pageController = PageController(viewportFraction: 0.9);
    // ストリーク判定用に、AIクイズ画面を操作していた時間を15秒おきに積算する。
    _studyTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      context.read<StreakService>().addStudySeconds(15);
    });
  }

  @override
  void dispose() {
    _pageController.dispose();
    _studyTimer?.cancel();
    super.dispose();
  }

  bool get _allAnswered => _answered.length == _round.length;

  void _handleAnswer(AiQuizItem item, bool correct) {
    if (_answered.containsKey(item.id)) return;
    setState(() {
      _answered[item.id] = correct;
      if (!correct) _wrong.add(item);
    });
    widget.onAnswer(item, correct);
  }

  void _startRound(List<AiQuizItem> items) {
    setState(() {
      _round = List.of(items);
      _answered.clear();
      _wrong.clear();
      _index = 0;
      _finished = false;
    });
    _pageController.jumpToPage(0);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
            _finished ? '4択クイズ' : '4択クイズ (${_index + 1}/${_round.length})'),
      ),
      body: _finished ? _resultView() : _quizBody(),
    );
  }

  String _labelOf(AiQuizItem it) {
    final q = it.question.trim();
    return q.length <= 14 ? q : '${q.substring(0, 14)}…';
  }

  Widget _resultView() {
    return AiQuizResultView<AiQuizItem>(
      total: _round.length,
      wrongItems: _wrong,
      labelFor: _labelOf,
      onRetryWrong: () => _startRound(_wrong),
      onRestart: () => _startRound(widget.items),
      onFinish: () => Navigator.pop(context),
    );
  }

  Widget _quizBody() {
    return Column(
      children: [
        const SizedBox(height: 10),
        Expanded(
          child: PageView.builder(
            controller: _pageController,
            itemCount: _round.length,
            onPageChanged: (i) => setState(() => _index = i),
            itemBuilder: (context, i) {
              return AnimatedBuilder(
                animation: _pageController,
                builder: (context, child) {
                  var scale = 1.0;
                  if (_pageController.position.haveDimensions) {
                    final page = _pageController.page ?? i.toDouble();
                    final diff = (page - i).abs();
                    scale = (1 - diff * 0.12).clamp(0.85, 1.0);
                  }
                  return Center(
                    child: Transform.scale(scale: scale, child: child),
                  );
                },
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                  child: _QuizCard(
                    item: _round[i],
                    onAnswer: (c) => _handleAnswer(_round[i], c),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 14),
        DotsIndicator(count: _round.length, index: _index),
        const SizedBox(height: 14),
        if (_allAnswered)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => setState(() => _finished = true),
                icon: const Icon(Icons.flag),
                label: const Text('結果を見る'),
                style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14)),
              ),
            ),
          ),
        const SizedBox(height: 18),
      ],
    );
  }
}

enum _ChoiceState { neutral, correct, wrong, disabled }

/// 4択クイズ形式: 選択肢をタップすると正誤が色でわかり、解説が表示される。
class _QuizCard extends StatefulWidget {
  const _QuizCard({required this.item, required this.onAnswer});

  final AiQuizItem item;
  final ValueChanged<bool> onAnswer;

  @override
  State<_QuizCard> createState() => _QuizCardState();
}

class _QuizCardState extends State<_QuizCard> {
  int? _selected;

  @override
  void didUpdateWidget(covariant _QuizCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item != widget.item) {
      _selected = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = widget.item;
    final answered = _selected != null;
    return Card(
      elevation: 3,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.question, style: theme.textTheme.titleMedium),
            const SizedBox(height: 20),
            for (var i = 0; i < item.choices.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _ChoiceButton(
                  text: item.choices[i],
                  state: !answered
                      ? _ChoiceState.neutral
                      : i == item.correctIndex
                          ? _ChoiceState.correct
                          : i == _selected
                              ? _ChoiceState.wrong
                              : _ChoiceState.disabled,
                  onTap: answered
                      ? null
                      : () {
                          setState(() => _selected = i);
                          widget.onAnswer(i == item.correctIndex);
                        },
                ),
              ),
            if (answered) ...[
              const SizedBox(height: 6),
              AnimatedOpacity(
                opacity: 1,
                duration: Motion.medium,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    item.explanation.isEmpty ? '解説はありません' : item.explanation,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ChoiceButton extends StatelessWidget {
  const _ChoiceButton({
    required this.text,
    required this.state,
    required this.onTap,
  });

  final String text;
  final _ChoiceState state;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Color bg;
    Color fg;
    IconData? icon;
    switch (state) {
      case _ChoiceState.neutral:
        bg = theme.colorScheme.surfaceContainerHighest;
        fg = theme.colorScheme.onSurface;
      case _ChoiceState.correct:
        bg = Colors.green.shade600;
        fg = Colors.white;
        icon = Icons.check_circle;
      case _ChoiceState.wrong:
        bg = Colors.red.shade600;
        fg = Colors.white;
        icon = Icons.cancel;
      case _ChoiceState.disabled:
        bg = theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5);
        fg = theme.colorScheme.onSurface.withValues(alpha: 0.5);
    }
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Expanded(child: Text(text, style: TextStyle(color: fg))),
              if (icon != null) Icon(icon, color: fg, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}
