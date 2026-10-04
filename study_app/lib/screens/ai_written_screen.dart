import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/claude_service.dart';
import '../data/streak_service.dart';
import '../models/models.dart';
import '../widgets/ai_quiz_result_view.dart';

/// AIが生成した記述式(自由記述)の問題を1問ずつ解いていく画面。
/// 採点は[onGrade]でClaudeに投げてもらい、結果の保存方法は[onAnswer]で
/// 呼び出し側に委ねている(document_screenのDocumentControllerに保存する想定)。
class AiWrittenScreen extends StatefulWidget {
  const AiWrittenScreen({
    super.key,
    required this.items,
    required this.onGrade,
    required this.onAnswer,
  });

  final List<AiWrittenItem> items;
  final Future<AiGradingResult?> Function(AiWrittenItem item, String answer)
      onGrade;
  final void Function(
      AiWrittenItem item, String answer, int score, String feedback) onAnswer;

  @override
  State<AiWrittenScreen> createState() => _AiWrittenScreenState();
}

class _AiWrittenScreenState extends State<AiWrittenScreen> {
  late List<AiWrittenItem> _round;
  final Set<String> _graded = {};
  final List<AiWrittenItem> _wrong = [];
  int _index = 0;
  bool _finished = false;
  Timer? _studyTimer;

  @override
  void initState() {
    super.initState();
    _round = List.of(widget.items);
    // ストリーク判定用に、記述問題画面を操作していた時間を15秒おきに積算する。
    _studyTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      context.read<StreakService>().addStudySeconds(15);
    });
  }

  @override
  void dispose() {
    _studyTimer?.cancel();
    super.dispose();
  }

  void _handleGraded(
      AiWrittenItem item, String answer, AiGradingResult result) {
    if (_graded.contains(item.id)) return;
    _graded.add(item.id);
    if (result.score < aiWrittenCorrectThreshold) _wrong.add(item);
    widget.onAnswer(item, answer, result.score, result.feedback);
  }

  void _startRound(List<AiWrittenItem> items) {
    setState(() {
      _round = List.of(items);
      _graded.clear();
      _wrong.clear();
      _index = 0;
      _finished = false;
    });
  }

  void _next() {
    setState(() {
      if (_index + 1 >= _round.length) {
        _finished = true;
      } else {
        _index++;
      }
    });
  }

  String _labelOf(AiWrittenItem it) {
    final q = it.question.trim();
    return q.length <= 14 ? q : '${q.substring(0, 14)}…';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title:
            Text(_finished ? '記述問題' : '記述問題 (${_index + 1}/${_round.length})'),
      ),
      body: _finished ? _resultView() : _questionView(),
    );
  }

  Widget _resultView() {
    return AiQuizResultView<AiWrittenItem>(
      total: _round.length,
      wrongItems: _wrong,
      labelFor: _labelOf,
      onRetryWrong: () => _startRound(_wrong),
      onRestart: () => _startRound(widget.items),
      onFinish: () => Navigator.pop(context),
    );
  }

  Widget _questionView() {
    final item = _round[_index];
    return _WrittenCard(
      key: ValueKey(item.id),
      item: item,
      onGrade: widget.onGrade,
      onGraded: (answer, result) => _handleGraded(item, answer, result),
      onNext: _next,
      isLast: _index + 1 >= _round.length,
    );
  }
}

class _WrittenCard extends StatefulWidget {
  const _WrittenCard({
    super.key,
    required this.item,
    required this.onGrade,
    required this.onGraded,
    required this.onNext,
    required this.isLast,
  });

  final AiWrittenItem item;
  final Future<AiGradingResult?> Function(AiWrittenItem item, String answer)
      onGrade;
  final void Function(String answer, AiGradingResult result) onGraded;
  final VoidCallback onNext;
  final bool isLast;

  @override
  State<_WrittenCard> createState() => _WrittenCardState();
}

class _WrittenCardState extends State<_WrittenCard> {
  late final TextEditingController _controller;
  bool _grading = false;
  AiGradingResult? _result;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.item.userAnswer ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final answer = _controller.text.trim();
    if (answer.isEmpty || _grading) return;
    setState(() {
      _grading = true;
      _error = null;
    });
    try {
      final result = await widget.onGrade(widget.item, answer);
      if (!mounted) return;
      if (result == null) {
        setState(() {
          _grading = false;
          _error = '添削に失敗しました。もう一度お試しください';
        });
        return;
      }
      setState(() {
        _grading = false;
        _result = result;
      });
      widget.onGraded(answer, result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _grading = false;
        _error = '添削に失敗しました: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = widget.item;
    final result = _result;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Card(
            elevation: 2,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(item.question, style: theme.textTheme.titleMedium),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _controller,
            minLines: 5,
            maxLines: null,
            enabled: result == null && !_grading,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              hintText: '解答を書いてください',
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
          const SizedBox(height: 16),
          if (result == null)
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _grading ? null : _submit,
                icon: _grading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.rate_review_outlined),
                label: Text(_grading ? '添削中...' : '添削してもらう'),
                style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14)),
              ),
            )
          else ...[
            _ScoreCard(result: result),
            const SizedBox(height: 12),
            Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('模範解答を見る'),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(item.modelAnswer),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: widget.onNext,
                icon: Icon(widget.isLast ? Icons.flag : Icons.arrow_forward),
                label: Text(widget.isLast ? '結果を見る' : '次へ'),
                style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14)),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ScoreCard extends StatelessWidget {
  const _ScoreCard({required this.result});

  final AiGradingResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ok = result.score >= aiWrittenCorrectThreshold;
    final color = ok ? Colors.green.shade600 : Colors.red.shade600;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(ok ? Icons.check_circle : Icons.error_outline, color: color),
              const SizedBox(width: 8),
              Text(
                '${result.score}点',
                style: theme.textTheme.titleLarge
                    ?.copyWith(color: color, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(result.feedback),
        ],
      ),
    );
  }
}
