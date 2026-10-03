import '../models/models.dart';
import 'fsrs.dart';

/// 付箋の復習スケジュール(FSRSによる忘却曲線)。
const fsrs = FsrsScheduler();

Duration _elapsedSince(Sticker s, DateTime now) {
  final last = s.lastReviewedAt;
  if (last == null || now.isBefore(last)) return Duration.zero;
  return now.difference(last);
}

/// 4段階の自己判定を付箋に反映し、次の復習日を決める。
/// 正誤の回数・最後の復習日時もここで更新する。
void applySrs(Sticker s, ReviewGrade grade, DateTime now) {
  final result = fsrs.review(
    memory: s.memory,
    state: s.cardState,
    elapsed: _elapsedSince(s, now),
    grade: grade,
  );
  if (grade == ReviewGrade.again && s.cardState == CardState.review) {
    s.lapses++;
  }
  s.memory = result.memory;
  s.cardState = result.state;
  s.reps++;
  s.nextReviewAt = now.add(result.interval);
  s.lastReviewedAt = now;
  if (grade.recalled) {
    s.correctCount++;
  } else {
    s.wrongCount++;
  }
  s.lastWrong = !grade.recalled;
}

/// 各評価ボタンを押した場合の次の復習までの間隔。
Map<ReviewGrade, Duration> previewSrs(Sticker s, DateTime now) => fsrs.preview(
      memory: s.memory,
      state: s.cardState,
      elapsed: _elapsedSince(s, now),
    );

/// 今思い出せる確率の推定(0〜1)。一度も復習していなければnull。
double? retentionOf(Sticker s, DateTime now) {
  final memory = s.memory;
  if (memory == null) return null;
  return fsrs.retrievability(
    memory,
    _elapsedSince(s, now).inSeconds / Duration.secondsPerDay,
  );
}

/// 復習期限が来ているか。まだ一度も復習していない付箋は、作った時点で期限扱い。
bool isDue(Sticker s, DateTime now) {
  final due = s.nextReviewAt;
  if (due == null) return true;
  return !due.isAfter(now);
}
