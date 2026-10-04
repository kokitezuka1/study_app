import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../models/models.dart';
import '../widgets/page_painter.dart';
import 'freeboard_layout.dart';

class HandwritingRecognitionService {
  static const _channel = MethodChannel('study_app/handwriting_recognition');

  static bool get isAvailablePlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  Future<String?> recognizePage(
    StudyPage page,
    ui.Image sizingImage,
  ) async {
    if (!isAvailablePlatform) return null;
    final handwriting =
        page.strokes.where((stroke) => !stroke.isMarker).toList();
    if (handwriting.isEmpty) return '';
    final png = await _render(page, sizingImage, handwriting);
    try {
      return await _channel.invokeMethod<String>('recognize', png);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('Handwriting recognition failed: $error');
      return null;
    }
  }

  /// 手書きの画像(PNG、白地に黒)の文字を読む。読めない端末では null。
  Future<String?> recognizePng(Uint8List png) async {
    if (!isAvailablePlatform) return null;
    try {
      return await _channel.invokeMethod<String>('recognize', png);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('Handwriting recognition failed: $error');
      return null;
    }
  }

  Future<Uint8List> _render(
    StudyPage page,
    ui.Image sizingImage,
    List<Stroke> strokes,
  ) async {
    final bounds = freeboardBounds(page);
    // Visionへ渡す画像は長辺4096px以内にしつつ、縦横比を保って
    // フリーボード端の手書きが切れないようにする。
    final longestSide = math.max(bounds.width, bounds.height);
    final outputScale = longestSide > 4096 ? 4096 / longestSide : 1.0;
    final width = math.max(1, (bounds.width * outputScale).round());
    final height = math.max(1, (bounds.height * outputScale).round());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = const Color(0xFFFFFFFF),
    );
    PagePainter(
      image: sizingImage,
      strokes: strokes,
      drawImage: false,
      workspaceInsets: freeboardInsets(page),
    ).paint(canvas, Size(width.toDouble(), height.toDouble()));
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    picture.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (data == null) throw StateError('手書き画像を生成できませんでした');
    return data.buffer.asUint8List();
  }
}
