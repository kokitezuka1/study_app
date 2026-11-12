import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// リキッドガラスの屈折シェーダー(shaders/liquid_glass.frag)。起動時に一度だけ読む。
abstract final class LiquidGlassShader {
  static ui.FragmentProgram? _program;
  static Future<void>? _loading;

  /// 読めていれば、屈折を使える(Impeller のみ)。
  static ui.FragmentProgram? get program =>
      ui.ImageFilter.isShaderFilterSupported ? _program : null;

  /// 書く・拡大するなどでキャンバスを操作している間は 0 より大きくなる。
  /// その間、ガラスは屈折をやめてぼかしだけにする(毎フレームのシェーダー処理を省く)。
  /// 指を離したら元の見た目に戻る。
  static final ValueNotifier<int> busy = ValueNotifier<int>(0);

  static Future<void> load() => _loading ??= () async {
        try {
          _program =
              await ui.FragmentProgram.fromAsset('shaders/liquid_glass.frag');
        } catch (error) {
          debugPrint('Liquid glass shader unavailable: $error');
        }
      }();
}

/// 後ろの景色をぼかし、ふちの近くでレンズのように曲げる(Apple の Liquid Glass の屈折)。
///
/// シェーダーは画面全体の座標で動くので、自分の画面上の位置を毎回渡す。スクロールなどで
/// 位置が変わったら、次のフレームで描き直して屈折の位置を合わせる。
/// シェーダーが使えないとき(Skia・テストなど)は、ぼかしだけにする。
class LiquidGlassBackdrop extends SingleChildRenderObjectWidget {
  const LiquidGlassBackdrop({
    super.key,
    super.child,
    required this.radius,
    this.blur = 12,
    this.thickness = 14,
    this.aberration = 0.06,
    this.rimLight = 0.06,
    this.saturation = 1.35,
  });

  final double radius;
  final double blur;

  /// ふちの厚み(屈折が起きる幅、論理ピクセル)。
  final double thickness;

  /// ふちの色ずれの強さ。
  final double aberration;

  /// ふちにたまる光の明るさ。
  final double rimLight;

  /// 後ろの色の彩度(1.0で元のまま)。
  final double saturation;

  @override
  RenderLiquidGlassBackdrop createRenderObject(BuildContext context) =>
      RenderLiquidGlassBackdrop(
        radius: radius,
        blur: blur,
        thickness: thickness,
        aberration: aberration,
        rimLight: rimLight,
        saturation: saturation,
        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      );

  @override
  void updateRenderObject(
      BuildContext context, RenderLiquidGlassBackdrop renderObject) {
    renderObject
      ..radius = radius
      ..blur = blur
      ..thickness = thickness
      ..aberration = aberration
      ..rimLight = rimLight
      ..saturation = saturation
      ..devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
  }
}

class RenderLiquidGlassBackdrop extends RenderProxyBox {
  RenderLiquidGlassBackdrop({
    required double radius,
    required double blur,
    required double thickness,
    required double aberration,
    required double rimLight,
    required double saturation,
    required double devicePixelRatio,
  })  : _radius = radius,
        _blur = blur,
        _thickness = thickness,
        _aberration = aberration,
        _rimLight = rimLight,
        _saturation = saturation,
        _dpr = devicePixelRatio;

  double _radius, _blur, _thickness, _aberration, _rimLight, _saturation, _dpr;

  set radius(double v) => _set(_radius, v, (x) => _radius = x);
  set blur(double v) => _set(_blur, v, (x) => _blur = x);
  set thickness(double v) => _set(_thickness, v, (x) => _thickness = x);
  set aberration(double v) => _set(_aberration, v, (x) => _aberration = x);
  set rimLight(double v) => _set(_rimLight, v, (x) => _rimLight = x);
  set saturation(double v) => _set(_saturation, v, (x) => _saturation = x);
  set devicePixelRatio(double v) => _set(_dpr, v, (x) => _dpr = x);

  void _set(double old, double v, void Function(double) assign) {
    if (old == v) return;
    assign(v);
    markNeedsPaint();
  }

  ui.FragmentShader? _shader;
  Offset? _paintedAt;
  bool _watching = false;

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _watching = true;
    LiquidGlassShader.busy.addListener(markNeedsPaint);
    _watch();
  }

  @override
  void detach() {
    _watching = false;
    LiquidGlassShader.busy.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }

  /// フレームのたびに画面上の位置を確かめ、動いていたら描き直す(フレームが無ければ何もしない)。
  void _watch() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!_watching || !attached) return;
      // 操作中は屈折を止めているので、位置の確認も要らない(終わったら描き直す)。
      if (_paintedAt != null && hasSize && LiquidGlassShader.busy.value == 0) {
        final now = localToGlobal(Offset.zero);
        if ((now - _paintedAt!).distanceSquared > 0.25) markNeedsPaint();
      }
      _watch();
    });
  }

  static List<double> _saturate(double s) {
    const r = 0.2126, g = 0.7152, b = 0.0722;
    final i = 1 - s;
    return [
      r * i + s, g * i, b * i, 0, 0, //
      r * i, g * i + s, b * i, 0, 0,
      r * i, g * i, b * i + s, 0, 0,
      0, 0, 0, 1, 0,
    ];
  }

  /// 計測用: 描き直した回数(PERF_LOG のときだけ main.dart が読む)。
  static int debugPaints = 0;

  @override
  void paint(PaintingContext context, Offset offset) {
    debugPaints++;
    final blur = ui.ImageFilter.compose(
      outer: ui.ColorFilter.matrix(_saturate(_saturation)),
      inner: ui.ImageFilter.blur(
          sigmaX: _blur, sigmaY: _blur, tileMode: TileMode.mirror),
    );
    ui.ImageFilter filter = blur;
    final program =
        LiquidGlassShader.busy.value > 0 ? null : LiquidGlassShader.program;
    if (program != null && hasSize) {
      final global = localToGlobal(Offset.zero);
      _paintedAt = global;
      final shader = _shader ??= program.fragmentShader();
      shader
        ..setFloat(2, global.dx * _dpr)
        ..setFloat(3, global.dy * _dpr)
        ..setFloat(4, size.width * _dpr)
        ..setFloat(5, size.height * _dpr)
        ..setFloat(6, _radius * _dpr)
        ..setFloat(7, _thickness * _dpr)
        ..setFloat(8, _aberration)
        ..setFloat(9, _rimLight);
      filter = ui.ImageFilter.compose(
          outer: ui.ImageFilter.shader(shader), inner: blur);
    }
    final layer = (this.layer as BackdropFilterLayer?) ?? BackdropFilterLayer();
    layer.filter = filter;
    this.layer = layer;
    context.pushLayer(layer, super.paint, offset);
  }
}
