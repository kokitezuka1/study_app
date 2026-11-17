import 'package:flutter/material.dart';

import 'liquid_glass.dart';

/// ノート画面で使う、パネルを横に並べられる最小の幅(1か所で決める)。
/// 入りきらないときは、サイドパネルではなくボタンの横のポップオーバー(iPhoneは下からのシート)に出す。
enum SidePanel {
  pageList(700),
  chat(700),
  search(900),
  ai(1050),
  split(900);

  const SidePanel(this.minWidth);
  final double minWidth;

  bool fits(double width) => width >= minWidth;
}

/// この幅をiPad・Macの広さとみなす(これ以上ならポップオーバー、未満ならシート)。
const double tabletMinWidth = 600;

bool isTabletWidth(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= tabletMinWidth;

/// iPad・Macでは[anchor](押したボタンや行の位置)の横のポップオーバー、iPhoneでは下からのシートで出す。
/// [anchor]が無ければ画面の上中央あたりを基準にする。
Future<T?> showAdaptiveSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  Rect? anchor,
  double popoverWidth = 420,
  bool showDragHandle = true,
}) {
  if (!isTabletWidth(context)) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: showDragHandle,
      builder: builder,
    );
  }
  final size = MediaQuery.sizeOf(context);
  return showGlassPopover<T>(
    context: context,
    anchor: anchor ?? Rect.fromLTWH(size.width / 2 - 22, 56, 44, 44),
    side: AxisDirection.down,
    width: popoverWidth,
    fitAnchor: true,
    builder: builder,
  );
}
