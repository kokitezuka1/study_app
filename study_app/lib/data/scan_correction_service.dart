import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// 写真で取り込んだプリントを、読みやすいスキャン画像へ整える。
///
/// 解析とピクセル変換はUI isolateを止めないよう[compute]で実行する。
class ScanCorrectionService {
  const ScanCorrectionService();

  Future<Uint8List> correct(Uint8List source) =>
      compute(_correctScanImage, source);

  /// メモリ使用量を抑えるため、複数ページは直列で処理する。
  Future<List<Uint8List>> correctAll(
    List<Uint8List> sources, {
    ValueChanged<int>? onProgress,
  }) async {
    final corrected = <Uint8List>[];
    for (var i = 0; i < sources.length; i++) {
      corrected.add(await correct(sources[i]));
      onProgress?.call(i + 1);
    }
    return corrected;
  }
}

Uint8List _correctScanImage(Uint8List source) {
  final decoded = img.decodeImage(source);
  if (decoded == null) throw const FormatException('画像を読み込めません');
  var image = img.bakeOrientation(decoded);

  final pageBounds = _detectPageBounds(image);
  if (pageBounds != null) {
    image = img.copyCrop(
      image,
      x: pageBounds.$1,
      y: pageBounds.$2,
      width: pageBounds.$3,
      height: pageBounds.$4,
    );
  }

  final correctionAngle = _estimateDeskewAngle(image);
  if (correctionAngle.abs() >= 0.35) {
    final originalWidth = image.width;
    final originalHeight = image.height;
    image.backgroundColor = img.ColorRgb8(255, 255, 255);
    final rotated = img.copyRotate(
      image,
      angle: correctionAngle,
      interpolation: img.Interpolation.linear,
    );
    image = img.copyCrop(
      rotated,
      x: math.max(0, (rotated.width - originalWidth) ~/ 2),
      y: math.max(0, (rotated.height - originalHeight) ~/ 2),
      width: math.min(originalWidth, rotated.width),
      height: math.min(originalHeight, rotated.height),
    );
  }

  _normalizePaperTone(image);
  const maxSide = 2200;
  final longest = math.max(image.width, image.height);
  if (longest > maxSide) {
    final scale = maxSide / longest;
    image = img.copyResize(
      image,
      width: math.max(1, (image.width * scale).round()),
      height: math.max(1, (image.height * scale).round()),
      interpolation: img.Interpolation.linear,
    );
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 91));
}

/// 画像中央を含む「周囲より明るく、低彩度の長方形」を紙とみなし、
/// 机や床が写った外側だけを安全に切り落とす。
(int, int, int, int)? _detectPageBounds(img.Image image) {
  if (image.width < 120 || image.height < 120) return null;
  final sample = _analysisImage(image, 640);
  final borderLuminance = _borderLuminance(sample);
  final threshold = math.max(145.0, borderLuminance + 18.0);
  final columnRatios = List<double>.filled(sample.width, 0);
  final rowRatios = List<double>.filled(sample.height, 0);

  for (var y = 0; y < sample.height; y++) {
    for (var x = 0; x < sample.width; x++) {
      final pixel = sample.getPixel(x, y);
      final luminance = _luminance(pixel);
      final saturation = _saturation(pixel);
      if (luminance >= threshold && saturation <= 0.48) {
        columnRatios[x]++;
        rowRatios[y]++;
      }
    }
  }
  for (var x = 0; x < columnRatios.length; x++) {
    columnRatios[x] /= sample.height;
  }
  for (var y = 0; y < rowRatios.length; y++) {
    rowRatios[y] /= sample.width;
  }

  final horizontal = _largestInterval(columnRatios, 0.30);
  final vertical = _largestInterval(rowRatios, 0.30);
  if (horizontal == null || vertical == null) return null;
  final sampleWidth = horizontal.$2 - horizontal.$1 + 1;
  final sampleHeight = vertical.$2 - vertical.$1 + 1;
  if (sampleWidth < sample.width * 0.52 ||
      sampleHeight < sample.height * 0.52) {
    return null;
  }

  final scaleX = image.width / sample.width;
  final scaleY = image.height / sample.height;
  final paddingX = sample.width * 0.012;
  final paddingY = sample.height * 0.012;
  final left = math.max(0, ((horizontal.$1 - paddingX) * scaleX).floor());
  final top = math.max(0, ((vertical.$1 - paddingY) * scaleY).floor());
  final right = math.min(
    image.width,
    ((horizontal.$2 + 1 + paddingX) * scaleX).ceil(),
  );
  final bottom = math.min(
    image.height,
    ((vertical.$2 + 1 + paddingY) * scaleY).ceil(),
  );

  // 切り落としがほぼ無い場合は再圧縮以外の形状変更をしない。
  if (left < image.width * 0.015 &&
      top < image.height * 0.015 &&
      right > image.width * 0.985 &&
      bottom > image.height * 0.985) {
    return null;
  }
  return (left, top, right - left, bottom - top);
}

(int, int)? _largestInterval(List<double> values, double threshold) {
  var bestStart = -1;
  var bestEnd = -1;
  var currentStart = -1;
  for (var i = 0; i <= values.length; i++) {
    final accepted = i < values.length && values[i] >= threshold;
    if (accepted && currentStart < 0) currentStart = i;
    if (!accepted && currentStart >= 0) {
      final end = i - 1;
      if (end - currentStart > bestEnd - bestStart) {
        bestStart = currentStart;
        bestEnd = end;
      }
      currentStart = -1;
    }
  }
  return bestStart < 0 ? null : (bestStart, bestEnd);
}

/// 文字行の水平投影が最も鋭くなる角度を探し、±3度の傾きを補正する。
double _estimateDeskewAngle(img.Image source) {
  final image = _analysisImage(source, 620);
  final darkPoints = <(int, int)>[];
  final stride =
      math.max(1, (math.sqrt(image.width * image.height / 90000))).floor();
  for (var y = 0; y < image.height; y += stride) {
    for (var x = 0; x < image.width; x += stride) {
      if (_luminance(image.getPixel(x, y)) < 165) darkPoints.add((x, y));
    }
  }
  if (darkPoints.length < 120) return 0;

  double score(double angle) {
    final slope = math.tan(angle * math.pi / 180);
    final bins = <int, int>{};
    for (final point in darkPoints) {
      final projectedRow = (point.$2 - point.$1 * slope).round();
      bins[projectedRow] = (bins[projectedRow] ?? 0) + 1;
    }
    var total = 0.0;
    for (final count in bins.values) {
      total += count * count;
    }
    return total;
  }

  final baseline = score(0);
  var bestAngle = 0.0;
  var bestScore = baseline;
  for (var angle = -3.0; angle <= 3.001; angle += 0.5) {
    final candidate = score(angle);
    if (candidate > bestScore) {
      bestScore = candidate;
      bestAngle = angle;
    }
  }
  if (bestScore < baseline * 1.075) return 0;
  return -bestAngle;
}

void _normalizePaperTone(img.Image image) {
  final histogram = List<int>.filled(256, 0);
  final stride =
      math.max(1, math.sqrt(image.width * image.height / 160000).floor());
  var samples = 0;
  for (var y = 0; y < image.height; y += stride) {
    for (var x = 0; x < image.width; x += stride) {
      histogram[_luminance(image.getPixel(x, y)).round().clamp(0, 255)]++;
      samples++;
    }
  }

  int percentile(double fraction) {
    final target = (samples * fraction).round();
    var accumulated = 0;
    for (var i = 0; i < histogram.length; i++) {
      accumulated += histogram[i];
      if (accumulated >= target) return i;
    }
    return 255;
  }

  final black = math.min(105, percentile(0.025));
  final white = math.max(205, percentile(0.90));
  final range = math.max(40, white - black);
  for (final pixel in image) {
    num level(num channel) => ((channel - black) * 255 / range).clamp(0, 255);
    image.setPixelRgba(
      pixel.x,
      pixel.y,
      level(pixel.r),
      level(pixel.g),
      level(pixel.b),
      pixel.a,
    );
  }
}

img.Image _analysisImage(img.Image image, int maxSide) {
  final longest = math.max(image.width, image.height);
  if (longest <= maxSide) return image;
  final scale = maxSide / longest;
  return img.copyResize(
    image,
    width: math.max(1, (image.width * scale).round()),
    height: math.max(1, (image.height * scale).round()),
    interpolation: img.Interpolation.average,
  );
}

double _borderLuminance(img.Image image) {
  var total = 0.0;
  var count = 0;
  final stepX = math.max(1, image.width ~/ 80);
  final stepY = math.max(1, image.height ~/ 80);
  for (var x = 0; x < image.width; x += stepX) {
    total += _luminance(image.getPixel(x, 0));
    total += _luminance(image.getPixel(x, image.height - 1));
    count += 2;
  }
  for (var y = 0; y < image.height; y += stepY) {
    total += _luminance(image.getPixel(0, y));
    total += _luminance(image.getPixel(image.width - 1, y));
    count += 2;
  }
  return count == 0 ? 255 : total / count;
}

double _luminance(img.Pixel pixel) =>
    pixel.r * 0.2126 + pixel.g * 0.7152 + pixel.b * 0.0722;

double _saturation(img.Pixel pixel) {
  final maximum = math.max(pixel.r, math.max(pixel.g, pixel.b)).toDouble();
  final minimum = math.min(pixel.r, math.min(pixel.g, pixel.b)).toDouble();
  return maximum == 0 ? 0 : (maximum - minimum) / maximum;
}
