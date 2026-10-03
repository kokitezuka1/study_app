import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:image/image.dart' as img;

import '../models/models.dart';
import 'home_server.dart';
import 'page_text_layout.dart';

/// AIが提案した暗記マーカーの候補1つ。座標はページ画像のピクセル座標。
class MarkerSuggestion {
  MarkerSuggestion({
    required this.id,
    required this.rect,
    required this.text,
    required this.reason,
    required this.priority,
  });

  final String id;
  final Rect rect;

  /// 隠す文字列(OCRの読み取り結果。数式などでは空)。
  final String text;
  final String reason;

  /// 1(必ず覚える)〜3(余裕があれば)。
  final int priority;
}

/// 自宅サーバーの Claude に、ページで暗記マーカーを引くべき箇所を尋ねる。
///
/// 位置はAIの座標ではなく、端末で読み取った文字の位置から求める。AIが
/// 選ぶのは「どの行のどの文字列か」だけなので、枠がずれにくい。
class MarkerSuggestionService {
  MarkerSuggestionService(this.config);

  final HomeServerConfig config;

  Future<List<MarkerSuggestion>> suggest({
    required StudyPage page,
    required ui.Image image,
    required String title,
    PageTextLayout? layout,
  }) async {
    if (!config.hasAi) {
      throw HomeServerException('サーバー連携(URLと合言葉)を設定してください');
    }
    final jpeg = await _pageJpeg(page, image);
    final w = page.imageWidth;
    final h = page.imageHeight;
    List<double> norm(Rect r) => [
          _round(r.left / w),
          _round(r.top / h),
          _round(r.width / w),
          _round(r.height / h),
        ];
    final lines = layout?.lines ?? const <OcrLine>[];
    final response = await HomeServerClient(config).postJson(
      '/ai/marker-suggestions',
      {
        'image': base64Encode(jpeg),
        'mediaType': 'image/jpeg',
        'title': title,
        'max': 12,
        'lines': [
          for (var i = 0; i < lines.length; i++)
            {'id': i, 'text': lines[i].text, 'box': norm(lines[i].bounds)},
        ],
        'existing': [for (final s in page.stickers) norm(s.rect)],
      },
      timeout: const Duration(seconds: 300),
    );
    return parse(response, page: page, layout: layout);
  }

  /// サーバーの応答を、ページ上の矩形つきの候補にする。
  @visibleForTesting
  static List<MarkerSuggestion> parse(
    Map<String, dynamic> response, {
    required StudyPage page,
    PageTextLayout? layout,
  }) {
    final result = <MarkerSuggestion>[];
    final raw = response['suggestions'];
    if (raw is! List) return result;
    for (final item in raw) {
      if (item is! Map) continue;
      final text = item['text'] as String? ?? '';
      final line = item['line'];
      Rect? rect;
      if (line is int && layout != null) {
        rect = layout.locate(line, text);
        if (rect != null) {
          // 文字にぴったりだと端が見えるので、文字の高さに応じて少し広げる。
          final pad = rect.height * 0.12;
          rect = rect.inflate(pad);
        }
      }
      final box = item['box'];
      if (rect == null && box is List && box.length >= 4) {
        final v = [for (final n in box.take(4)) (n as num).toDouble()];
        rect = Rect.fromLTWH(v[0] * page.imageWidth, v[1] * page.imageHeight,
            v[2] * page.imageWidth, v[3] * page.imageHeight);
      }
      if (rect == null || rect.width < 2 || rect.height < 2) continue;
      if (_overlapsSticker(rect, page) ||
          result.any((s) => _overlapRatio(s.rect, rect!) > 0.5)) {
        continue;
      }
      result.add(MarkerSuggestion(
        id: '${DateTime.now().microsecondsSinceEpoch}-${result.length}',
        rect: rect,
        text: text,
        reason: item['reason'] as String? ?? '',
        priority: ((item['priority'] as num?)?.toInt() ?? 2).clamp(1, 3),
      ));
    }
    return result;
  }

  static bool _overlapsSticker(Rect rect, StudyPage page) =>
      page.stickers.any((s) => _overlapRatio(s.rect, rect) > 0.5);

  /// 小さい方の矩形の面積に対する重なりの割合。
  static double _overlapRatio(Rect a, Rect b) {
    final i = a.intersect(b);
    if (i.width <= 0 || i.height <= 0) return 0;
    final smaller = math.min(a.width * a.height, b.width * b.height);
    return smaller <= 0 ? 0 : i.width * i.height / smaller;
  }

  static double _round(double v) => (v.clamp(0.0, 1.0) * 10000).round() / 10000;

  /// Claude の画像入力に合う大きさ(長辺1568px)のJPEG。手書きも重ねる。
  static Future<Uint8List> _pageJpeg(StudyPage page, ui.Image image) async {
    final rendered =
        await PageTextLayoutService.renderPage(page, image, maxSide: 1568);
    try {
      final data =
          await rendered.toByteData(format: ui.ImageByteFormat.rawRgba);
      return await compute(_encodeJpeg, (
        rendered.width,
        rendered.height,
        data!.buffer.asUint8List(),
      ));
    } finally {
      rendered.dispose();
    }
  }
}

Uint8List _encodeJpeg((int, int, Uint8List) input) {
  final (width, height, rgba) = input;
  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgba.buffer,
    numChannels: 4,
  );
  return img.encodeJpg(image, quality: 85);
}
