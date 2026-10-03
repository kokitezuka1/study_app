import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../data/image_crop_service.dart';
import '../data/repository.dart';

/// 固定された切り取り枠の下で画像をピンチ拡大・移動する、iOS写真風の画面。
class ImageCropScreen extends StatefulWidget {
  const ImageCropScreen({
    super.key,
    required this.bytes,
    required this.aspectRatio,
  });

  final Uint8List bytes;
  final double aspectRatio;

  @override
  State<ImageCropScreen> createState() => _ImageCropScreenState();
}

class _ImageCropScreenState extends State<ImageCropScreen> {
  ui.Image? _decoded;
  Object? _loadError;
  double _zoom = 1;
  Offset _offset = Offset.zero;
  double _startZoom = 1;
  Offset _startOffset = Offset.zero;
  Offset _startFocal = Offset.zero;
  Size _viewport = Size.zero;
  Size _baseDisplay = Size.zero;
  bool _saving = false;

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

  void _onScaleStart(ScaleStartDetails details) {
    _startZoom = _zoom;
    _startOffset = _offset;
    _startFocal = details.localFocalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    final viewport = _viewport;
    if (viewport.isEmpty) return;
    final nextZoom = (_startZoom * details.scale).clamp(1.0, 6.0).toDouble();
    final ratio = nextZoom / _startZoom;
    final center = Offset(viewport.width / 2, viewport.height / 2);
    final nextOffset = _startOffset +
        (details.localFocalPoint - _startFocal) +
        (_startFocal - center - _startOffset) * (1 - ratio);
    setState(() {
      _zoom = nextZoom;
      _offset = _clampOffset(nextOffset, nextZoom);
    });
  }

  Offset _clampOffset(Offset value, double zoom) {
    final maxX = math.max(
      0.0,
      (_baseDisplay.width * zoom - _viewport.width) / 2,
    );
    final maxY = math.max(
      0.0,
      (_baseDisplay.height * zoom - _viewport.height) / 2,
    );
    return Offset(
      value.dx.clamp(-maxX, maxX).toDouble(),
      value.dy.clamp(-maxY, maxY).toDouble(),
    );
  }

  Future<void> _finish() async {
    final image = _decoded;
    if (image == null || _saving || _viewport.isEmpty) return;
    setState(() => _saving = true);
    try {
      final baseScale = _baseDisplay.width / image.width;
      final renderedScale = baseScale * _zoom;
      final imageTopLeft = Offset(
        (_viewport.width - _baseDisplay.width * _zoom) / 2 + _offset.dx,
        (_viewport.height - _baseDisplay.height * _zoom) / 2 + _offset.dy,
      );
      final crop = Rect.fromLTWH(
        -imageTopLeft.dx / renderedScale,
        -imageTopLeft.dy / renderedScale,
        _viewport.width / renderedScale,
        _viewport.height / renderedScale,
      );
      final result = await cropImageBytes(widget.bytes, crop);
      if (mounted) Navigator.pop(context, result);
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('画像を切り取れませんでした: $error')),
      );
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
                  : Text(
                      '画像を読み込めませんでした',
                      style: Theme.of(context)
                          .textTheme
                          .bodyLarge
                          ?.copyWith(color: Colors.white),
                    ),
            )
          : LayoutBuilder(
              builder: (context, constraints) {
                final aspect = widget.aspectRatio.clamp(0.3, 3.0).toDouble();
                var width =
                    math.min(constraints.maxWidth - 32, 720.0).toDouble();
                var height = width / aspect;
                final maxHeight = math.max(100.0, constraints.maxHeight - 80);
                if (height > maxHeight) {
                  height = maxHeight;
                  width = height * aspect;
                }
                final viewport = Size(width, height);
                final baseScale = math.max(
                  width / image.width,
                  height / image.height,
                );
                _viewport = viewport;
                _baseDisplay = Size(
                  image.width * baseScale,
                  image.height * baseScale,
                );
                _offset = _clampOffset(_offset, _zoom);
                return Column(
                  children: [
                    Expanded(
                      child: Center(
                        child: Container(
                          width: width,
                          height: height,
                          decoration: BoxDecoration(
                            border: Border.all(color: Colors.white, width: 2),
                          ),
                          child: ClipRect(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onScaleStart: _onScaleStart,
                              onScaleUpdate: _onScaleUpdate,
                              onDoubleTap: () => setState(() {
                                _zoom = 1;
                                _offset = Offset.zero;
                              }),
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  Transform.translate(
                                    offset: _offset,
                                    child: Transform.scale(
                                      scale: _zoom,
                                      child: SizedBox(
                                        width: _baseDisplay.width,
                                        height: _baseDisplay.height,
                                        child: Image.memory(
                                          widget.bytes,
                                          fit: BoxFit.fill,
                                          gaplessPlayback: true,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const _CropGrid(),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 12, 16, 22),
                      child: Text(
                        'ピンチで拡大・縮小、ドラッグで位置を調整',
                        style: TextStyle(color: Colors.white70),
                      ),
                    ),
                  ],
                );
              },
            ),
    );
  }
}

class _CropGrid extends StatelessWidget {
  const _CropGrid();

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        child: CustomPaint(
          painter: _CropGridPainter(),
        ),
      ),
    );
  }
}

class _CropGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.55)
      ..strokeWidth = 0.7;
    canvas.drawLine(
      Offset(size.width / 3, 0),
      Offset(size.width / 3, size.height),
      paint,
    );
    canvas.drawLine(
      Offset(size.width * 2 / 3, 0),
      Offset(size.width * 2 / 3, size.height),
      paint,
    );
    canvas.drawLine(
      Offset(0, size.height / 3),
      Offset(size.width, size.height / 3),
      paint,
    );
    canvas.drawLine(
      Offset(0, size.height * 2 / 3),
      Offset(size.width, size.height * 2 / 3),
      paint,
    );
  }

  @override
  bool shouldRepaint(_CropGridPainter oldDelegate) => false;
}
