import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// ネイティブのPencil描画が受け付けない範囲(ツールバー・ポップオーバー・パネル)。
///
/// ネイティブの描画ビューはFlutterの画面全体の上に重なるので、何もしないと
/// キャンバスの上に浮かんだ部品の上でも線が描かれてしまう。部品を
/// [InkExclusionZone]で包むと、その範囲(画面の座標)が[InkExclusions.rects]に
/// 入り、ネイティブ側はその範囲で始まった入力を受け付けず、Flutterの
/// タップ処理に任せる。
class InkExclusions {
  InkExclusions._();

  static final Set<RenderBox> _boxes = {};

  /// 今、画面に出ている除外範囲(画面の座標)。
  static List<Rect> rects() {
    final result = <Rect>[];
    for (final box in _boxes) {
      if (!box.attached || !box.hasSize || box.size.isEmpty) continue;
      result.add(MatrixUtils.transformRect(
          box.getTransformTo(null), Offset.zero & box.size));
    }
    return result;
  }

  @visibleForTesting
  static int get count => _boxes.length;
}

class InkExclusionZone extends SingleChildRenderObjectWidget {
  const InkExclusionZone({super.key, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderInkExclusion();
}

class _RenderInkExclusion extends RenderProxyBox {
  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    InkExclusions._boxes.add(this);
  }

  @override
  void detach() {
    InkExclusions._boxes.remove(this);
    super.detach();
  }
}
