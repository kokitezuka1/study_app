import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/streak_service.dart';
import '../models/models.dart';
import '../widgets/ai_quiz_result_view.dart';
import '../widgets/dots_indicator.dart';
import '../widgets/apple_design.dart';

/// AIが生成した類似問題をフラッシュカード形式(タップで表裏フリップ)で学習する画面。
/// 4択クイズ形式は ai_quiz_screen.dart の AiQuizScreen に分離している。
/// 解答結果の保存方法は[onAnswer]で呼び出し側に委ねているので、
/// 単一プリント(document_screen)にも、教科横断のグループ問題にも使える。
class AiFlashcardScreen extends StatefulWidget {
  const AiFlashcardScreen(
      {super.key, required this.items, required this.onAnswer});

  final List<AiQuizItem> items;
  final void Function(AiQuizItem item, bool correct) onAnswer;

  @override
  State<AiFlashcardScreen> createState() => _AiFlashcardScreenState();
}

class _AiFlashcardScreenState extends State<AiFlashcardScreen> {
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
    // ストリーク判定用に、フラッシュカード画面を操作していた時間を15秒おきに積算する。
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
        title: Text(_finished
            ? 'フラッシュカード'
            : 'フラッシュカード (${_index + 1}/${_round.length})'),
      ),
      body: _finished ? _resultView() : _flashcardBody(),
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

  Widget _flashcardBody() {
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
                  child: _FlashcardView(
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

/// フラッシュカード形式: タップで表(問題)/裏(答え+解説)を3Dフリップ。
class _FlashcardView extends StatefulWidget {
  const _FlashcardView({required this.item, required this.onAnswer});

  final AiQuizItem item;
  final ValueChanged<bool> onAnswer;

  @override
  State<_FlashcardView> createState() => _FlashcardViewState();
}

class _FlashcardViewState extends State<_FlashcardView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _showBack = false;
  bool _answered = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: Motion.medium,
    );
  }

  @override
  void didUpdateWidget(covariant _FlashcardView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item != widget.item) {
      _showBack = false;
      _answered = false;
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _flip() {
    if (_showBack) {
      _controller.reverse();
    } else {
      _controller.forward();
    }
    setState(() => _showBack = !_showBack);
  }

  void _report(bool correct) {
    if (_answered) return;
    setState(() => _answered = true);
    widget.onAnswer(correct);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = widget.item;
    final answer = item.correctIndex < item.choices.length
        ? item.choices[item.correctIndex]
        : '';

    return Column(
      children: [
        Expanded(
          child: GestureDetector(
            onTap: _flip,
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, child) {
                final angle = _controller.value * math.pi;
                final showFront = angle < math.pi / 2;
                final content = showFront
                    ? _cardFace(
                        theme: theme,
                        color: theme.colorScheme.primaryContainer,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              item.question,
                              style: theme.textTheme.titleLarge,
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              'タップして答えを見る',
                              style: theme.textTheme.bodySmall
                                  ?.copyWith(color: theme.colorScheme.outline),
                            ),
                          ],
                        ),
                      )
                    : Transform(
                        alignment: Alignment.center,
                        transform: Matrix4.identity()..rotateY(math.pi),
                        child: _cardFace(
                          theme: theme,
                          color: theme.colorScheme.secondaryContainer,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                answer,
                                style: theme.textTheme.titleLarge
                                    ?.copyWith(fontWeight: FontWeight.bold),
                                textAlign: TextAlign.center,
                              ),
                              if (item.explanation.isNotEmpty) ...[
                                const SizedBox(height: 12),
                                Text(item.explanation,
                                    textAlign: TextAlign.center),
                              ],
                            ],
                          ),
                        ),
                      );
                return Transform(
                  alignment: Alignment.center,
                  transform: Matrix4.identity()
                    ..setEntry(3, 2, 0.0015)
                    ..rotateY(angle),
                  child: content,
                );
              },
            ),
          ),
        ),
        if (_showBack) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _answered ? null : () => _report(false),
                  icon: const Icon(Icons.close),
                  label: const Text('まちがえた'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red.shade700,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _answered ? null : () => _report(true),
                  icon: const Icon(Icons.circle_outlined),
                  label: const Text('できた'),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.green.shade700,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _cardFace({
    required ThemeData theme,
    required Color color,
    required Widget child,
  }) {
    return Card(
      elevation: 3,
      color: color,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Container(
        width: double.infinity,
        constraints: const BoxConstraints(minHeight: 320),
        padding: const EdgeInsets.all(24),
        child: Center(child: SingleChildScrollView(child: child)),
      ),
    );
  }
}
