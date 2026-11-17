import 'package:flutter_test/flutter_test.dart';
import 'package:study_app/screens/image_crop_screen.dart';

void main() {
  test('自由な四角: 隅は2辺、辺は1辺だけ動き、範囲の外へは出ない', () {
    const full = CropRect.full;
    final corner = full.dragged(CropHandle.topLeft, 0.2, 0.3);
    expect((corner.left, corner.top, corner.right, corner.bottom),
        (0.2, 0.3, 1.0, 1.0));
    final edge = full.dragged(CropHandle.right, -0.4, 0.5);
    expect((edge.left, edge.top, edge.right, edge.bottom), (0.0, 0.0, 0.6, 1.0));
    // 反対側を越えない(最小の大きさを守る)。
    final tiny = full.dragged(CropHandle.left, 5, 0);
    expect(tiny.width, closeTo(CropRect.minSide, 1e-9));
    // 動かすときは外へ出ない。
    final moved = const CropRect(0.1, 0.1, 0.5, 0.5)
        .dragged(CropHandle.move, 2, -2);
    expect((moved.right, moved.top), (1.0, 0.0));
    expect(moved.width, closeTo(0.4, 1e-9));
  });
}
