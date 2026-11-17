import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../data/image_crop_service.dart';
import '../data/repository.dart';
import '../widgets/adaptive_sheet.dart';
import '../widgets/apple_design.dart';

/// 切り取る範囲(0〜1の割合)。四隅と四辺のつまみで自由な四角に変えられる。
class CropRect {
  const CropRect(this.left, this.top, this.right, this.bottom);

  static const full = CropRect(0, 0, 1, 1);

  final double left, top, right, bottom;

  double get width => right - left;
  double get height => bottom - top;

  /// 最小の大きさ(割合)。これより小さくはできない。
  static const minSide = 0.08;

  /// 左右・上下の辺を[dx],[dy]だけ動かす(つまみの位置[handle]に応じて)。
  CropRect dragged(CropHandle handle, double dx, double dy) {
    var l = left, t = top, r = right, b = bottom;
    if (handle == CropHandle.move) {
      final mx = dx.clamp(-l, 1 - r).toDouble();
      final my = dy.clamp(-t, 1 - b).toDouble();
      return CropRect(l + mx, t + my, r + mx, b + my);
    }
    if (handle.movesLeft) l = (l + dx).clamp(0, r - minSide).toDouble();
    if (handle.movesRight) r = (r + dx).clamp(l + minSide, 1).toDouble();
    if (handle.movesTop) t = (t + dy).clamp(0, b - minSide).toDouble();
    if (handle.movesBottom) b = (b + dy).clamp(t + minSide, 1).toDouble();
    return CropRect(l, t, r, b);
  }
}

enum CropHandle {
  move,
  topLeft,
  top,
  topRight,
  right,
  bottomRight,
  bottom,
  bottomLeft,
  left;

  bool get movesLeft => this == topLeft || this == left || this == bottomLeft;
  bool get movesRight =>
      this == topRight || this == right || this == bottomRight;
  bool get movesTop => this == topLeft || this == top || this == topRight;
  bool get movesBottom =>
      this == bottomLeft || this == bottom || this == bottomRight;
}

/// 画像を自由な四角に切り取る画面(四隅・四辺のつまみで範囲を変える)。
/// iPad・Macでは画面全体ではなく、フォームシートの大きさのダイアログで開く。
class ImageCropScreen extends StatefulWidget {
  const ImageCropScreen({super.key, required this.bytes});

  final Uint8List bytes;

  /// 切り取った画像(JPEG)を返す。やめたらnull。
  static Future<Uint8List?> show(BuildContext context, Uint8List bytes) {
    if (!isTabletWidth(context)) {
      return Navigator.push<Uint8List>(
        context,
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => ImageCropScreen(bytes: bytes),
        ),
      );
    }
    return showDialog<Uint8List>(
      context: context,
      builder: (_) => Dialog(
        clipBehavior: Clip.antiAlias,
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(40),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppleDesign.radius3xl)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720, maxHeight: 760),
          child: ImageCropScreen(bytes: bytes),
        ),
      ),
    );
  }

  @override
  State<ImageCropScreen> createState() => _ImageCropScreenState();
}

class _ImageCropScreenState extends State<ImageCropScreen> {
  ui.Image? _decoded;
  Object? _loadError;
  CropRect _crop = CropRect.full;
  CropHandle? _handle;
  bool _saving = false;

  static const _grab = 28.0;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  Future<void> _decode() async {
    try {
      final image = await decodeUiImage(widget.bytes);
      if (!mounted) {
        image.dispose();
        return;
      }
      setState(() => _decoded = image);
    } catch (error) {
      if (mounted) setState(() => _loadError = error);
    }
  }

  @override
  void dispose() {
    _decoded?.dispose();
    super.dispose();
  }

  CropHandle? _hit(Offset p, Size size) {
    final l = _crop.left * size.width;
    final r = _crop.right * size.width;
    final t = _crop.top * size.height;
    final b = _crop.bottom * size.height;
    final nearL = (p.dx - l).abs() <= _grab;
    final nearR = (p.dx - r).abs() <= _grab;
    final nearT = (p.dy - t).abs() <= _grab;
    final nearB = (p.dy - b).abs() <= _grab;
    final inX = p.dx > l - _grab && p.dx < r + _grab;
    final inY = p.dy > t - _grab && p.dy < b + _grab;
    if (nearT && nearL) return CropHandle.topLeft;
    if (nearT && nearR) return CropHandle.topRight;
    if (nearB && nearL) return CropHandle.bottomLeft;
    if (nearB && nearR) return CropHandle.bottomRight;
    if (nearT && inX) return CropHandle.top;
    if (nearB && inX) return CropHandle.bottom;
    if (nearL && inY) return CropHandle.left;
    if (nearR && inY) return CropHandle.right;
    if (p.dx > l && p.dx < r && p.dy > t && p.dy < b) return CropHandle.move;
    return null;
  }

  Future<void> _finish() async {
    final image = _decoded;
    if (image == null || _saving) return;
    setState(() => _saving = true);
    try {
      final rect = Rect.fromLTRB(
        _crop.left * image.width,
        _crop.top * image.height,
        _crop.right * image.width,
        _crop.bottom * image.height,
      );
      final result = await cropImageBytes(widget.bytes, rect);
      if (mounted) Navigator.pop(context, result);
    } catch (error) {
      debugPrint('画像の切り取り: $error');
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('画像を切り取れませんでした')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = _decoded;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('切り取り'),
        leading: TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        leadingWidth: 70,
        actions: [
          TextButton(
            key: const ValueKey('crop-done'),
            onPressed: image == null || _saving ? null : _finish,
            child: _saving
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('完了'),
          ),
        ],
      ),
      body: image == null
          ? Center(
              child: _loadError == null
                  ? const CircularProgressIndicator()
                  : const Text('画像を読み込めませんでした',
                      style: TextStyle(color: Colors.white)),
            )
          : LayoutBuilder(builder: (context, constraints) {
              final avail = Size(
                math.max(100, constraints.maxWidth - 48),
                math.max(100, constraints.maxHeight - 48),
              );
              final scale = math.min(
                avail.width / image.width,
                avail.height / image.height,
              );
              final size = Size(image.width * scale, image.height * scale);
              return Center(
                child: SizedBox(
                  width: size.width,
                  height: size.height,
                  child: GestureDetector(
                    key: const ValueKey('crop-area'),
                    behavior: HitTestBehavior.opaque,
                    onPanStart: (d) => _handle = _hit(d.localPosition, size),
                    onPanUpdate: (d) {
                      final handle = _handle;
                      if (handle == null) return;
                      setState(() => _crop = _crop.dragged(
                            handle,
                            d.delta.dx / size.width,
                            d.delta.dy / size.height,
                          ));
                    },
                    onPanEnd: (_) => _handle = null,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.memory(widget.bytes,
                            fit: BoxFit.fill, gaplessPlayback: true),
                        CustomPaint(painter: _CropPainter(_crop)),
                      ],
                    ),
                  ),
                ),
              );
            }),
      bottomNavigationBar: const SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 4, 16, 14),
          child: Text(
            '四隅や辺のつまみをドラッグして範囲を決めます',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white70),
          ),
        ),
      ),
    );
  }
}

class _CropPainter extends CustomPainter {
  _CropPainter(this.crop);

  final CropRect crop;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTRB(crop.left * size.width, crop.top * size.height,
        crop.right * size.width, crop.bottom * size.height);
    // 範囲の外を暗くする。
    final dim = Paint()..color = Colors.black54;
    canvas.drawPath(
      Path()
        ..addRect(Offset.zero & size)
        ..addRect(r)
        ..fillType = PathFillType.evenOdd,
      dim,
    );
    final line = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(r, line);
    final grid = Paint()
      ..color = Colors.white54
      ..strokeWidth = 1;
    for (var i = 1; i < 3; i++) {
      canvas.drawLine(Offset(r.left + r.width * i / 3, r.top),
          Offset(r.left + r.width * i / 3, r.bottom), grid);
      canvas.drawLine(Offset(r.left, r.top + r.height * i / 3),
          Offset(r.right, r.top + r.height * i / 3), grid);
    }
    final dot = Paint()..color = Colors.white;
    for (final p in [
      r.topLeft,
      r.topCenter,
      r.topRight,
      r.centerRight,
      r.bottomRight,
      r.bottomCenter,
      r.bottomLeft,
      r.centerLeft,
    ]) {
      canvas.drawCircle(p, 7, dot);
    }
  }

  @override
  bool shouldRepaint(_CropPainter old) => old.crop != crop;
}
