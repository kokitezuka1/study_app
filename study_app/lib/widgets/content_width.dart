import 'package:flutter/widgets.dart';

/// 広い画面(iPad・Mac)で、リスト状の画面の中身を読みやすい幅に収める。
/// 狭い画面では何もしない(そのまま全幅)。
class ContentWidth extends StatelessWidget {
  const ContentWidth({super.key, required this.child, this.maxWidth = 760});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: child,
        ),
      );
}
