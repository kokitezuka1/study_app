import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// カードの答えを手書きする欄の中身(線の集まり)。
class AnswerPadController extends ChangeNotifier {
  final List<List<Offset>> _strokes = [];
  List<Offset>? _current;

  List<List<Offset>> get strokes => [
        ..._strokes,
        if (_current case final c?) c,
      ];

  bool get isEmpty => _strokes.isEmpty && (_current?.isEmpty ?? true);

  void start(Offset p) {
    _current = [p];
    notifyListeners();
  }

  void extend(Offset p) {
    final c = _current;
    if (c == null) return;
    if (c.isNotEmpty && (c.last - p).distance < 0.8) return;
    c.add(p);
    notifyListeners();
  }

  void end() {
    final c = _current;
    _current = null;
    if (c != null && c.isNotEmpty) _strokes.add(c);
    notifyListeners();
  }

  void undo() {
    if (_strokes.isEmpty) return;
    _strokes.removeLast();
    notifyListeners();
  }

  void clear() {
    _strokes.clear();
    _current = null;
    notifyListeners();
  }

  /// 文字を読むための画像(白地に黒、書いた範囲だけ、余白つき)。
  Future<ui.Image?> toImage({double scale = 2}) async {
    final all = strokes.where((s) => s.isNotEmpty).toList();
    if (all.isEmpty) return null;
    var bounds = Rect.fromPoints(all.first.first, all.first.first);
    for (final s in all) {
      for (final p in s) {
        bounds = bounds
            .expandToInclude(Rect.fromCenter(center: p, width: 1, height: 1));
      }
    }
    bounds = bounds.inflate(24);
    final width = math.max(1, (bounds.width * scale).round());
    final height = math.max(1, (bounds.height * scale).round());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawRect(Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
          Paint()..color = Colors.white)
      ..scale(scale)
      ..translate(-bounds.left, -bounds.top);
    _paintStrokes(canvas, all, Colors.black, 3.2);
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    picture.dispose();
    return image;
  }
}

void _paintStrokes(
    Canvas canvas, List<List<Offset>> strokes, Color color, double width) {
  final paint = Paint()
    ..color = color
    ..strokeWidth = width
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..style = PaintingStyle.stroke;
  for (final s in strokes) {
    if (s.length == 1) {
      canvas.drawCircle(s.first, width / 2, paint..style = PaintingStyle.fill);
      paint.style = PaintingStyle.stroke;
      continue;
    }
    final path = Path()..moveTo(s.first.dx, s.first.dy);
    for (var i = 1; i < s.length - 1; i++) {
      final mid = Offset.lerp(s[i], s[i + 1], 0.5)!;
      path.quadraticBezierTo(s[i].dx, s[i].dy, mid.dx, mid.dy);
    }
    path.lineTo(s.last.dx, s.last.dy);
    canvas.drawPath(path, paint);
  }
}

/// カードの答えを手書きする欄。Pencilを使っているときは、指や手のひらでは書かない。
class AnswerPad extends StatefulWidget {
  const AnswerPad({
    super.key,
    required this.controller,
    this.pencilOnly = false,
    this.enabled = true,
    this.footer,
  });

  final AnswerPadController controller;

  /// true なら、指(touch)では書かない(手のひらを置いても線が出ないように)。
  final bool pencilOnly;
  final bool enabled;

  /// 欄の下に出すもの(読み取った文字など)。
  final Widget? footer;

  @override
  State<AnswerPad> createState() => _AnswerPadState();
}

class _AnswerPadState extends State<AnswerPad> {
  int? _pointer;
  bool _sawStylus = false;

  bool _accepts(PointerEvent e) {
    if (!widget.enabled) return false;
    if (e.kind == PointerDeviceKind.stylus ||
        e.kind == PointerDeviceKind.invertedStylus) {
      _sawStylus = true;
      return true;
    }
    if (e.kind == PointerDeviceKind.touch &&
        (widget.pencilOnly || _sawStylus)) {
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: Listener(
                      key: const ValueKey('answer-pad'),
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (e) {
                        if (_pointer != null || !_accepts(e)) return;
                        _pointer = e.pointer;
                        widget.controller.start(e.localPosition);
                      },
                      onPointerMove: (e) {
                        if (e.pointer != _pointer) return;
                        widget.controller.extend(e.localPosition);
                      },
                      onPointerUp: (e) {
                        if (e.pointer != _pointer) return;
                        _pointer = null;
                        widget.controller.end();
                      },
                      onPointerCancel: (e) {
                        if (e.pointer != _pointer) return;
                        _pointer = null;
                        widget.controller.end();
                      },
                      child: AnimatedBuilder(
                        animation: widget.controller,
                        builder: (context, _) => CustomPaint(
                          painter: _PadPainter(
                            widget.controller.strokes,
                            theme.colorScheme.onSurface,
                            theme.colorScheme.outlineVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                  AnimatedBuilder(
                    animation: widget.controller,
                    builder: (context, _) => widget.controller.isEmpty
                        ? IgnorePointer(
                            child: Center(
                              child: Text('ここに答えを書く',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                      color: theme.colorScheme.outline)),
                            ),
                          )
                        : Positioned(
                            top: 4,
                            right: 4,
                            child: Row(
                              children: [
                                IconButton(
                                  tooltip: '1つ戻す',
                                  icon: const Icon(
                                      CupertinoIcons.arrow_uturn_left,
                                      size: 20),
                                  onPressed: widget.controller.undo,
                                ),
                                IconButton(
                                  tooltip: '消す',
                                  icon: const Icon(CupertinoIcons.trash,
                                      size: 20),
                                  onPressed: widget.controller.clear,
                                ),
                              ],
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
          if (widget.footer case final footer?)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
              child: footer,
            ),
        ],
      ),
    );
  }
}

class _PadPainter extends CustomPainter {
  _PadPainter(this.strokes, this.ink, this.guide);

  final List<List<Offset>> strokes;
  final Color ink;
  final Color guide;

  @override
  void paint(Canvas canvas, Size size) {
    // 書く位置の目安になる薄い罫線。
    final line = Paint()
      ..color = guide.withValues(alpha: 0.5)
      ..strokeWidth = 1;
    for (var y = size.height * 0.68; y < size.height; y += 64) {
      canvas.drawLine(Offset(16, y), Offset(size.width - 16, y), line);
    }
    _paintStrokes(canvas, strokes, ink, 3);
  }

  @override
  bool shouldRepaint(_PadPainter old) => true;
}

/// 手書きを読んだ文字が、カードの答えと合っていそうか(自信がなければ null)。
bool? judgeHandwrittenAnswer(String written, String answer) {
  final w = normalizeAnswer(written);
  if (w.isEmpty) return null;
  final candidates = answerCandidates(answer);
  if (candidates.isEmpty) return null;
  for (final c in candidates) {
    if (c.isEmpty) continue;
    if (w == c) return true;
    // 選択問題: 「③」や「3」とだけ書いたとき。
    if (RegExp(r'^\d+$').hasMatch(c) && w == c) return true;
    if (c.length >= 3 && w.length >= 3) {
      if (w.contains(c)) return true;
      if (c.contains(w) && w.length >= (c.length * 0.7).ceil()) return true;
      if (_similar(w, c) >= 0.8) return true;
    }
  }
  return false;
}

/// 答えの書き方のゆれをそろえる(全角→半角、①→1、記号・空白を取る、小文字)。
String normalizeAnswer(String s) {
  final b = StringBuffer();
  for (final r in s.runes) {
    var c = r;
    if (c >= 0xFF01 && c <= 0xFF5E) c -= 0xFEE0; // 全角英数
    if (c >= 0x2460 && c <= 0x2473) {
      b.write(c - 0x2460 + 1); // ①〜⑳
      continue;
    }
    final ch = String.fromCharCode(c);
    if (RegExp(r'[\s、。，．,.!?！？・\x27"“”‘’「」『』()（）\[\]［］〈〉【】:：;；\-ー―~〜_/／]')
        .hasMatch(ch)) {
      continue;
    }
    b.write(ch.toLowerCase());
  }
  return b.toString();
}

/// 答えとして認める書き方の候補。
List<String> answerCandidates(String answer) {
  final out = <String>{};
  // 括弧の中の補足(「（to を削る）」など)を除いたもの。
  final core = answer.replaceAll(RegExp(r'[（(][^）)]*[）)]'), ' ').trim();
  for (final base in {answer, core}) {
    out.add(normalizeAnswer(base));
    for (final piece in base.split(RegExp(r'[/／、,;；]|または|\bor\b'))) {
      out.add(normalizeAnswer(piece));
    }
    // 「③ go」→「3」と「go」。
    final m = RegExp(r'^\s*([①-⑳]|\d+)[\s.．)）]*(.*)$').firstMatch(base);
    if (m != null) {
      out.add(normalizeAnswer(m.group(1)!));
      if (m.group(2)!.trim().isNotEmpty) out.add(normalizeAnswer(m.group(2)!));
    }
  }
  out.remove('');
  return out.toList();
}

/// 2つの文字列の似ている度合い(0〜1、編集距離から)。
double _similar(String a, String b) {
  final n = a.length, m = b.length;
  var prev = List<int>.generate(m + 1, (j) => j);
  for (var i = 1; i <= n; i++) {
    final cur = List<int>.filled(m + 1, 0)..[0] = i;
    for (var j = 1; j <= m; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      cur[j] =
          math.min(math.min(cur[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost);
    }
    prev = cur;
  }
  return 1 - prev[m] / math.max(n, m);
}
