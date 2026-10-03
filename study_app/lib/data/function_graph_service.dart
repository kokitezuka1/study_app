import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

typedef GraphEvaluator = double Function(double x);

class FunctionGraphSuggestion {
  const FunctionGraphSuggestion({
    required this.equation,
    required this.expression,
    required this.evaluate,
  });

  final String equation;
  final String expression;
  final GraphEvaluator evaluate;
}

/// Visionが読み取った手書きから関数式を抽出し、ページへ貼れる
/// 座標軸付きのグラフPNGを生成する。
class FunctionGraphService {
  const FunctionGraphService();

  FunctionGraphSuggestion? detect(String recognizedText) {
    final normalizedText = recognizedText
        .replaceAll('\r', '\n')
        .replaceAll('＝', '=')
        .replaceAll('ｙ', 'y')
        .replaceAll('Ｘ', 'x')
        .replaceAll('ｘ', 'x');
    final candidates = <String>[];
    for (final line in normalizedText.split(RegExp(r'[\n;,]'))) {
      final compact = line.replaceAll(RegExp(r'\s+'), '');
      final match = RegExp(
        r'(?:y|f\(x\))=([^\u3001。「」：:]+)',
        caseSensitive: false,
      ).firstMatch(compact);
      if (match != null) candidates.add(match.group(1)!);
    }
    // OCRが改行を失った場合のフォールバック。
    if (candidates.isEmpty) {
      final compact = normalizedText.replaceAll(RegExp(r'\s+'), '');
      final match = RegExp(
        r'(?:y|f\(x\))=([0-9xX+\-*/^().²³π√×÷a-zA-Z]+)',
      ).firstMatch(compact);
      if (match != null) candidates.add(match.group(1)!);
    }

    for (final raw in candidates) {
      final expression = _normalizeExpression(raw);
      if (!expression.contains('x') || expression.length > 80) continue;
      try {
        final parser = _ExpressionParser(expression);
        final evaluator = parser.parse();
        // グラフ化できない式やOCR誤認を早期に除外する。
        final probes = [-2.0, -1.0, 0.0, 1.0, 2.0]
            .map(evaluator)
            .where((value) => value.isFinite)
            .length;
        if (probes < 2) continue;
        return FunctionGraphSuggestion(
          equation: 'y = ${_displayExpression(expression)}',
          expression: expression,
          evaluate: evaluator,
        );
      } on FormatException {
        // 次の候補を試す。
      }
    }
    return null;
  }

  Future<Uint8List> render(
    FunctionGraphSuggestion suggestion, {
    int width = 1200,
    int height = 820,
    double xMin = -10,
    double xMax = 10,
    double yMin = -10,
    double yMax = 10,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final size = Size(width.toDouble(), height.toDouble());
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);

    const left = 74.0;
    const right = 28.0;
    const top = 82.0;
    const bottom = 58.0;
    final plot = Rect.fromLTRB(left, top, width - right, height - bottom);
    double sx(double x) => plot.left + (x - xMin) / (xMax - xMin) * plot.width;
    double sy(double y) =>
        plot.bottom - (y - yMin) / (yMax - yMin) * plot.height;

    final gridPaint = Paint()
      ..color = const Color(0xFFE5E5EA)
      ..strokeWidth = 1;
    for (var x = xMin.ceil(); x <= xMax.floor(); x++) {
      canvas.drawLine(Offset(sx(x.toDouble()), plot.top),
          Offset(sx(x.toDouble()), plot.bottom), gridPaint);
    }
    for (var y = yMin.ceil(); y <= yMax.floor(); y++) {
      canvas.drawLine(Offset(plot.left, sy(y.toDouble())),
          Offset(plot.right, sy(y.toDouble())), gridPaint);
    }

    final axisPaint = Paint()
      ..color = const Color(0xFF3A3A3C)
      ..strokeWidth = 2.2;
    if (xMin <= 0 && xMax >= 0) {
      canvas.drawLine(
          Offset(sx(0), plot.top), Offset(sx(0), plot.bottom), axisPaint);
    }
    if (yMin <= 0 && yMax >= 0) {
      canvas.drawLine(
          Offset(plot.left, sy(0)), Offset(plot.right, sy(0)), axisPaint);
    }
    canvas.drawRect(
      plot,
      Paint()
        ..color = const Color(0xFF8E8E93)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    canvas.save();
    canvas.clipRect(plot);
    final graphPaint = Paint()
      ..color = const Color(0xFF007AFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path();
    var drawing = false;
    const samples = 1000;
    for (var i = 0; i <= samples; i++) {
      final x = xMin + (xMax - xMin) * i / samples;
      final y = suggestion.evaluate(x);
      final visible = y.isFinite && y.abs() < 1e6;
      if (!visible) {
        drawing = false;
        continue;
      }
      final point = Offset(sx(x), sy(y));
      if (!drawing ||
          point.dy < plot.top - plot.height ||
          point.dy > plot.bottom + plot.height) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
      drawing = true;
    }
    canvas.drawPath(path, graphPaint);
    canvas.restore();

    final title = TextPainter(
      text: TextSpan(
        text: suggestion.equation,
        style: const TextStyle(
          color: Color(0xFF1C1C1E),
          fontSize: 36,
          fontWeight: FontWeight.w700,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: width - 140);
    title.paint(canvas, const Offset(left, 22));

    final range = TextPainter(
      text: const TextSpan(
        text: 'x: -10 〜 10   y: -10 〜 10',
        style: TextStyle(color: Color(0xFF8E8E93), fontSize: 22),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    range.paint(canvas, Offset(plot.right - range.width, height - 42));

    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    picture.dispose();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('グラフ画像を生成できませんでした');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  }
}

String _normalizeExpression(String value) {
  var result = value
      .toLowerCase()
      .replaceAll('ｘ', 'x')
      .replaceAll('＋', '+')
      .replaceAll('−', '-')
      .replaceAll('–', '-')
      .replaceAll('－', '-')
      .replaceAll('×', '*')
      .replaceAll('·', '*')
      .replaceAll('÷', '/')
      .replaceAll('／', '/')
      .replaceAll('＾', '^')
      .replaceAll('²', '^2')
      .replaceAll('³', '^3')
      .replaceAll('π', 'pi')
      .replaceAll('√', 'sqrt')
      .replaceAll(RegExp(r'\s+'), '');
  // OCRが行末の説明文を連結した場合、数式として使える文字だけを残す。
  result = result.replaceAll(RegExp(r'[^0-9x+\-*/^().a-z]'), '');
  return result;
}

String _displayExpression(String expression) =>
    expression.replaceAll('^2', '²').replaceAll('^3', '³').replaceAll('*', '×');

abstract class _ExpressionNode {
  double value(double x);
}

class _ValueNode implements _ExpressionNode {
  const _ValueNode(this.evaluate);
  final GraphEvaluator evaluate;
  @override
  double value(double x) => evaluate(x);
}

class _ExpressionParser {
  _ExpressionParser(this.source);

  final String source;
  int index = 0;

  GraphEvaluator parse() {
    final node = _expression();
    if (index != source.length) {
      throw FormatException('解釈できない式です', source, index);
    }
    return node.value;
  }

  _ExpressionNode _expression() {
    var left = _term();
    while (_peek('+') || _peek('-')) {
      final operator = source[index++];
      final right = _term();
      final previous = left;
      left = _ValueNode((x) => operator == '+'
          ? previous.value(x) + right.value(x)
          : previous.value(x) - right.value(x));
    }
    return left;
  }

  _ExpressionNode _term() {
    var left = _power();
    while (index < source.length) {
      String? operator;
      if (_peek('*') || _peek('/')) {
        operator = source[index++];
      } else if (_startsPrimary()) {
        operator = '*'; // 2xや(x+1)(x-1)の省略乗算
      }
      if (operator == null) break;
      final right = _power();
      final previous = left;
      left = _ValueNode((x) => operator == '*'
          ? previous.value(x) * right.value(x)
          : previous.value(x) / right.value(x));
    }
    return left;
  }

  _ExpressionNode _power() {
    var base = _unary();
    if (_peek('^')) {
      index++;
      final exponent = _power();
      final previous = base;
      base = _ValueNode(
        (x) => math.pow(previous.value(x), exponent.value(x)).toDouble(),
      );
    }
    return base;
  }

  _ExpressionNode _unary() {
    if (_peek('+')) {
      index++;
      return _unary();
    }
    if (_peek('-')) {
      index++;
      final node = _unary();
      return _ValueNode((x) => -node.value(x));
    }
    return _primary();
  }

  _ExpressionNode _primary() {
    if (_peek('(')) {
      index++;
      final node = _expression();
      _expect(')');
      return node;
    }
    if (_peek('x')) {
      index++;
      return const _ValueNode(_identity);
    }
    if (_isDigit(_current) || _peek('.')) {
      final start = index;
      while (_isDigit(_current) || _peek('.')) {
        index++;
      }
      final number = double.tryParse(source.substring(start, index));
      if (number == null) throw FormatException('数値を読み取れません');
      return _ValueNode((_) => number);
    }
    if (_isLetter(_current)) {
      final start = index;
      while (_isLetter(_current)) {
        index++;
      }
      final name = source.substring(start, index);
      if (name == 'pi') return _ValueNode((_) => math.pi);
      if (name == 'e') return _ValueNode((_) => math.e);
      final argument = _peek('(')
          ? (() {
              index++;
              final node = _expression();
              _expect(')');
              return node;
            })()
          : _unary();
      return _function(name, argument);
    }
    throw FormatException('式を読み取れません', source, index);
  }

  _ExpressionNode _function(String name, _ExpressionNode argument) {
    return switch (name) {
      'sin' => _ValueNode((x) => math.sin(argument.value(x))),
      'cos' => _ValueNode((x) => math.cos(argument.value(x))),
      'tan' => _ValueNode((x) => math.tan(argument.value(x))),
      'sqrt' => _ValueNode((x) => math.sqrt(argument.value(x))),
      'abs' => _ValueNode((x) => argument.value(x).abs()),
      'exp' => _ValueNode((x) => math.exp(argument.value(x))),
      'ln' => _ValueNode((x) => math.log(argument.value(x))),
      'log' => _ValueNode((x) => math.log(argument.value(x)) / math.ln10),
      _ => throw FormatException('未対応の関数です: $name'),
    };
  }

  bool _startsPrimary() =>
      _peek('(') ||
      _peek('x') ||
      _peek('.') ||
      _isDigit(_current) ||
      _isLetter(_current);

  String get _current => index < source.length ? source[index] : '';
  bool _peek(String value) => index < source.length && source[index] == value;
  bool _isDigit(String value) =>
      value.isNotEmpty &&
      value.codeUnitAt(0) >= 48 &&
      value.codeUnitAt(0) <= 57;
  bool _isLetter(String value) =>
      value.isNotEmpty && RegExp(r'[a-z]').hasMatch(value);

  void _expect(String value) {
    if (!_peek(value)) throw FormatException('$value が必要です', source, index);
    index++;
  }
}

double _identity(double x) => x;
