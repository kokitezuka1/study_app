import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:share_plus/share_plus.dart';

/// 共有シートを開く関数。テストでは差し替えて、渡された [ShareParams] を調べる。
typedef ShareFunction = Future<void> Function(ShareParams params);

/// アプリ全体で共有に使う入口。`SharePlus` を直接呼ばず、必ず [shareWithOrigin] を通す
/// (iPadの共有シートは、出す位置(sharePositionOrigin)が無いと開けないため)。
ShareFunction shareFunction = (params) => SharePlus.instance.share(params);

/// 押したボタン(や選択範囲)の位置。無いときは画面の中央に小さな枠を置く。
Rect shareOriginFor({BuildContext? context, Rect? origin}) {
  if (origin != null && !origin.isEmpty) return origin;
  if (context != null && context.mounted) {
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize && box.attached) {
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (!rect.isEmpty) return rect;
    }
  }
  final views = ui.PlatformDispatcher.instance.views;
  final size = views.isEmpty
      ? const Size(1024, 768)
      : views.first.physicalSize / views.first.devicePixelRatio;
  return Rect.fromCenter(
      center: Offset(size.width / 2, size.height / 2), width: 2, height: 2);
}

/// ファイルを共有シートに渡す。[origin] か [context] のどちらかで、出す位置を決める。
Future<void> shareFilesWithOrigin({
  required List<XFile> files,
  String? subject,
  BuildContext? context,
  Rect? origin,
}) =>
    shareFunction(ShareParams(
      files: files,
      subject: subject,
      sharePositionOrigin: shareOriginFor(context: context, origin: origin),
    ));
