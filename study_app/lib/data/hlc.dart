/// ハイブリッド論理時計(HLC)。同期の「部品ごとの版」に使う。
///
/// 版は文字列 `"<ミリ秒13桁>-<カウンタ4桁>-<端末id>"`。文字列の大小がそのまま新旧になる。
/// 版が無い古いデータは `"0"`(どの版より古い)。
///
/// - [tick] この端末で何かを直したとき。必ず前の版より大きいものを返す。
/// - [observe] 他の端末の版を受け取ったとき。以後の [tick] はそれより大きくなる
///   (端末の時計が数分ずれていても、後から直した方が勝つ)。
class Hlc {
  Hlc({this.device = 'local', int Function()? now})
      : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// アプリ全体で1つの時計。同期エンジンが端末idと保存先をつなぐ。
  static final Hlc shared = Hlc();

  /// 版が無いことを表す。
  static const zero = '0';

  String device;
  final int Function() _now;
  int _ms = 0;
  int _counter = 0;

  /// 進むたびに呼ばれる(直近の値を保存する用)。
  void Function(String value)? onAdvance;

  /// 今の値(まだ一度も進めていなければ [zero])。
  String get current => _ms == 0 ? zero : _format(_ms, _counter, device);

  static String _format(int ms, int counter, String device) =>
      '${ms.toString().padLeft(13, '0')}-${counter.toString().padLeft(4, '0')}-$device';

  /// ミリ秒から作る版(古い端末が送ったデータの「いつ送ったか」を版にする用)。
  static String fromMillis(int ms, [String device = 'legacy']) =>
      _format(ms, 0, device);

  /// 保存しておいた値から復元する。今より小さければ無視する(逆戻りしない)。
  void restore(String? value) {
    final parsed = parse(value);
    if (parsed == null) return;
    _absorb(parsed.ms, parsed.counter);
  }

  /// この端末の出来事に新しい版を付ける。
  String tick() {
    final pt = _now();
    if (pt > _ms) {
      _ms = pt;
      _counter = 0;
    } else {
      _counter++;
      if (_counter > 9999) {
        _ms++;
        _counter = 0;
      }
    }
    final v = _format(_ms, _counter, device);
    onAdvance?.call(v);
    return v;
  }

  /// 受け取った版を取り込む。以後の [tick] は、これより大きな版になる。
  void observe(String? remote) {
    final parsed = parse(remote);
    if (parsed == null) return;
    final before = (_ms, _counter);
    _absorb(parsed.ms, parsed.counter);
    if (before != (_ms, _counter)) onAdvance?.call(_format(_ms, _counter, device));
  }

  void _absorb(int rms, int rc) {
    if (rms > _ms || (rms == _ms && rc > _counter)) {
      _ms = rms;
      _counter = rc;
    }
  }

  /// `"<ms>-<counter>-<device>"` を読む(読めなければ null。`"0"` も null)。
  static ({int ms, int counter, String device})? parse(String? v) {
    if (v == null || v.length < 19) return null;
    final first = v.indexOf('-');
    if (first != 13) return null;
    final second = v.indexOf('-', first + 1);
    if (second != 18) return null;
    final ms = int.tryParse(v.substring(0, 13));
    final counter = int.tryParse(v.substring(14, 18));
    if (ms == null || counter == null) return null;
    return (ms: ms, counter: counter, device: v.substring(19));
  }

  /// 版の物理時刻(ミリ秒)。読めなければ 0。
  static int millisOf(String? v) => parse(v)?.ms ?? 0;
}
