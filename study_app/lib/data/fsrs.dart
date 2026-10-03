import 'dart:math' as math;

/// 復習時の自己判定(4段階)。値はFSRSの評価値(1〜4)。
enum ReviewGrade {
  again(1, 'もう一度'),
  hard(2, '難しい'),
  good(3, '正解'),
  easy(4, '簡単');

  const ReviewGrade(this.value, this.label);

  final int value;
  final String label;

  bool get recalled => this != again;

  static ReviewGrade fromValue(int value) =>
      values.firstWhere((g) => g.value == value, orElse: () => good);
}

/// カードの学習段階。
enum CardState { newCard, learning, review, relearning }

/// 1枚のカードの記憶状態。
class FsrsMemory {
  const FsrsMemory({required this.stability, required this.difficulty});

  /// 記憶の安定度(日)。この日数が経つと、思い出せる確率が90%まで下がる。
  final double stability;

  /// 難しさ 1(易)〜10(難)。
  final double difficulty;
}

/// 1回の復習を反映した結果。
class FsrsResult {
  const FsrsResult({
    required this.memory,
    required this.state,
    required this.interval,
  });

  final FsrsMemory memory;
  final CardState state;

  /// 次の復習までの間隔。
  final Duration interval;
}

/// FSRS-5(Free Spaced Repetition Scheduler)による忘却曲線の計算。
///
/// 各カードの「安定度」と「難しさ」を推定し、思い出せる確率が
/// [desiredRetention](既定90%)まで下がる直前に次の復習を予定する。
/// 計算式と既定パラメータは open-spaced-repetition/fsrs4anki の FSRS-5 に従う。
class FsrsScheduler {
  const FsrsScheduler({
    this.desiredRetention = 0.9,
    this.weights = defaultWeights,
    this.maximumIntervalDays = 36500,
    this.relearnDelay = const Duration(minutes: 10),
  });

  /// FSRS-5の既定パラメータ(多数の利用者の復習履歴から最適化された値)。
  static const defaultWeights = [
    0.40255, 1.18385, 3.173, 15.69105, 7.1949, 0.5345, 1.4604, 0.0046, //
    1.54575, 0.1192, 1.01925, 1.9395, 0.11, 0.29605, 2.2698, 0.2315, //
    2.9898, 0.51655, 0.6621,
  ];

  static const _decay = -0.5;
  static const _factor = 19 / 81;

  final double desiredRetention;
  final List<double> weights;
  final int maximumIntervalDays;

  /// 「もう一度」のあと、同じ日のうちにもう一度出す間隔。
  final Duration relearnDelay;

  /// 前回の復習から[elapsedDays]日後に思い出せる確率(0〜1)。
  double retrievability(FsrsMemory memory, double elapsedDays) {
    if (elapsedDays <= 0) return 1;
    return math
        .pow(1 + _factor * elapsedDays / memory.stability, _decay)
        .toDouble();
  }

  /// 思い出せる確率が[desiredRetention]になるまでの日数。
  double intervalDays(double stability) =>
      stability / _factor * (math.pow(desiredRetention, 1 / _decay) - 1);

  /// [grade]で答えた結果を返す。
  /// [memory]が null なら新しいカード。[elapsed]は前回の復習からの経過時間。
  FsrsResult review({
    required FsrsMemory? memory,
    required CardState state,
    required Duration elapsed,
    required ReviewGrade grade,
  }) {
    final next = _nextMemory(memory, elapsed, grade);
    if (grade == ReviewGrade.again) {
      return FsrsResult(
        memory: next,
        state: memory == null ? CardState.learning : CardState.relearning,
        interval: relearnDelay,
      );
    }
    var days = intervalDays(next.stability)
        .round()
        .clamp(1, maximumIntervalDays)
        .toInt();
    // 復習段階のカードは「難しい ≤ 正解 < 簡単」の順に間隔が並ぶようにする。
    if (state == CardState.review && memory != null) {
      final hard = _days(_nextMemory(memory, elapsed, ReviewGrade.hard));
      final good = math.max(
          _days(_nextMemory(memory, elapsed, ReviewGrade.good)), hard + 1);
      days = switch (grade) {
        ReviewGrade.hard => math.min(hard, good),
        ReviewGrade.good => good,
        ReviewGrade.easy => math.max(days, good + 1),
        ReviewGrade.again => days,
      };
    }
    return FsrsResult(
      memory: next,
      state: CardState.review,
      interval: Duration(days: days.clamp(1, maximumIntervalDays).toInt()),
    );
  }

  /// 4つの評価それぞれを選んだ場合の、次の復習までの間隔(ボタン表示用)。
  Map<ReviewGrade, Duration> preview({
    required FsrsMemory? memory,
    required CardState state,
    required Duration elapsed,
  }) =>
      {
        for (final grade in ReviewGrade.values)
          grade: review(
            memory: memory,
            state: state,
            elapsed: elapsed,
            grade: grade,
          ).interval,
      };

  int _days(FsrsMemory memory) => intervalDays(memory.stability)
      .round()
      .clamp(1, maximumIntervalDays)
      .toInt();

  FsrsMemory _nextMemory(
    FsrsMemory? memory,
    Duration elapsed,
    ReviewGrade grade,
  ) {
    final w = weights;
    final g = grade.value;
    if (memory == null) {
      return FsrsMemory(
        stability: math.max(w[g - 1], 0.1),
        difficulty: _initialDifficulty(g),
      );
    }
    final elapsedDays = elapsed.inSeconds / Duration.secondsPerDay;
    final difficulty = _nextDifficulty(memory.difficulty, g);
    final double stability;
    if (elapsedDays < 1) {
      // 同じ日のうちの復習(短期記憶)。
      stability = memory.stability * math.exp(w[17] * (g - 3 + w[18]));
    } else {
      final r = retrievability(memory, elapsedDays);
      stability = grade == ReviewGrade.again
          ? _forgetStability(memory, r)
          : _recallStability(memory, r, g);
    }
    return FsrsMemory(
      stability:
          stability.clamp(0.1, maximumIntervalDays.toDouble()).toDouble(),
      difficulty: difficulty,
    );
  }

  double _initialDifficulty(int g) =>
      (weights[4] - math.exp(weights[5] * (g - 1)) + 1)
          .clamp(1.0, 10.0)
          .toDouble();

  double _nextDifficulty(double d, int g) {
    final delta = -weights[6] * (g - 3);
    final damped = d + delta * (10 - d) / 9;
    // 「簡単」の初期難易度へ少しずつ戻す(難しさが上がり続けないように)。
    final reverted =
        weights[7] * _initialDifficulty(4) + (1 - weights[7]) * damped;
    return reverted.clamp(1.0, 10.0).toDouble();
  }

  double _recallStability(FsrsMemory m, double r, int g) {
    final w = weights;
    final hardPenalty = g == 2 ? w[15] : 1.0;
    final easyBonus = g == 4 ? w[16] : 1.0;
    return m.stability *
        (1 +
            math.exp(w[8]) *
                (11 - m.difficulty) *
                math.pow(m.stability, -w[9]) *
                (math.exp(w[10] * (1 - r)) - 1) *
                hardPenalty *
                easyBonus);
  }

  double _forgetStability(FsrsMemory m, double r) {
    final w = weights;
    final s = w[11] *
        math.pow(m.difficulty, -w[12]) *
        (math.pow(m.stability + 1, w[13]) - 1) *
        math.exp(w[14] * (1 - r));
    return math.min(s, m.stability);
  }
}

/// 間隔を「10分後」「3日後」「2か月後」のような短い表記にする。
String formatReviewInterval(Duration d) {
  if (d.inMinutes < 60) return '${math.max(1, d.inMinutes)}分後';
  if (d.inHours < 24) return '${d.inHours}時間後';
  final days = d.inDays;
  if (days < 30) return '$days日後';
  if (days < 365) return '${(days / 30).round()}か月後';
  final years = days / 365;
  return years < 10 ? '${years.toStringAsFixed(1)}年後' : '${years.round()}年後';
}
