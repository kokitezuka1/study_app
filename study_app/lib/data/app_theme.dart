import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../widgets/apple_design.dart';

/// Apple HIGに沿ったアプリ共通テーマ。
///
/// iOSのグループ表示の配色(背景 F2F2F7 / 黒、面は白 / 1C1C1E)、システムブルー1色の強調、
/// なめらかな角丸、0.5ptの区切り線、iOSに近い文字の大きさ(本文17・補足13)にそろえる。
/// 色の自動生成(シード)で出る紫・ピンクの面は使わず、強調色を薄く敷いた面にする。
class AppTheme {
  static ThemeData light(
          {String? fontFamily, List<String>? fontFamilyFallback}) =>
      _build(Brightness.light, fontFamily, fontFamilyFallback);
  static ThemeData dark(
          {String? fontFamily, List<String>? fontFamilyFallback}) =>
      _build(Brightness.dark, fontFamily, fontFamilyFallback);

  static ThemeData _build(
      Brightness brightness, String? family, List<String>? fallback) {
    final dark = brightness == Brightness.dark;
    final primary = dark ? AppleDesign.accentDark : AppleDesign.accent;
    final scaffold = dark ? AppleDesign.groupedDark : AppleDesign.groupedLight;
    final surface = dark ? AppleDesign.surfaceDark : AppleDesign.surfaceLight;
    final surface2 =
        dark ? AppleDesign.surface2Dark : AppleDesign.surface2Light;
    final fill = dark
        ? Colors.white.withValues(alpha: 0.08)
        : AppleDesign.slate.withValues(alpha: 0.06);
    final hairline = dark
        ? Colors.white.withValues(alpha: 0.09)
        : AppleDesign.slate.withValues(alpha: 0.10);
    final label = dark ? const Color(0xFFEFF3F2) : AppleDesign.slate;
    final secondaryLabel = dark ? const Color(0xFFA9B6B9) : AppleDesign.slate60;
    final glassField = dark
        ? Colors.white.withValues(alpha: 0.07)
        : Colors.white.withValues(alpha: 0.55);
    final glassEdge = dark
        ? Colors.white.withValues(alpha: 0.10)
        : Colors.white.withValues(alpha: 0.75);
    // 強調の青を薄く敷いた面(選んだもの)。
    final tinted = Color.alphaBlend(
        primary.withValues(alpha: dark ? 0.16 : 0.08), surface);

    final scheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: brightness,
    ).copyWith(
      primary: primary,
      onPrimary: Colors.white,
      primaryContainer: tinted,
      onPrimaryContainer: label,
      secondary: primary,
      onSecondary: Colors.white,
      secondaryContainer: tinted,
      onSecondaryContainer: label,
      tertiary: AppleDesign.indigo,
      tertiaryContainer: tinted,
      onTertiaryContainer: label,
      error: AppleDesign.red,
      surface: surface,
      onSurface: label,
      onSurfaceVariant: secondaryLabel,
      surfaceContainerLowest: scaffold,
      surfaceContainerLow: surface,
      surfaceContainer: surface,
      surfaceContainerHigh: surface2,
      surfaceContainerHighest: surface2,
      surfaceTint: Colors.transparent,
      outline: hairline,
      outlineVariant: hairline,
      shadow: Colors.black,
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      fontFamily: family,
      fontFamilyFallback: fallback,
      // 画面の地は、ページごとに敷く淡い色の背景(AmbientBackground)を透かす。
      scaffoldBackgroundColor: Colors.transparent,
      canvasColor: surface,
      splashFactory: NoSplash.splashFactory,
      splashColor: Colors.transparent,
      highlightColor: label.withValues(alpha: dark ? 0.08 : 0.05),
      hoverColor: label.withValues(alpha: dark ? 0.06 : 0.035),
      focusColor: primary.withValues(alpha: 0.12),
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.iOS: _AmbientPageTransitionsBuilder(),
          TargetPlatform.macOS: _AmbientPageTransitionsBuilder(),
          TargetPlatform.android: _AmbientPageTransitionsBuilder(),
        },
      ),
    );

    TextStyle? style(TextStyle? s,
            {double? size, FontWeight? weight, Color? color, double? height}) =>
        s?.copyWith(
          fontSize: size,
          height: height,
          letterSpacing: AppleDesign.tracking(size ?? s.fontSize ?? 15),
          fontWeight: weight,
          color: color,
        );
    final t = base.textTheme;
    // iOSの文字の大きさ(Large Title 34・Title1 28・Title2 22・Title3 20・Headline 17・
    // Body 17・Callout 16・Subheadline 15・Footnote 13・Caption 12)。
    // 文字の大きさにメリハリをつける: 画面の題 30・見出し 20・本文 15・補足 13・ラベル 12。
    final textTheme = t.copyWith(
      displayLarge: style(t.displayLarge, color: label),
      displayMedium: style(t.displayMedium, color: label),
      displaySmall: style(t.displaySmall,
          size: 34, weight: FontWeight.w700, color: label, height: 1.1),
      headlineLarge: style(t.headlineLarge,
          size: 30, weight: FontWeight.w700, color: label, height: 1.15),
      headlineMedium: style(t.headlineMedium,
          size: 24, weight: FontWeight.w700, color: label, height: 1.2),
      headlineSmall: style(t.headlineSmall,
          size: 20, weight: FontWeight.w700, color: label, height: 1.25),
      titleLarge: style(t.titleLarge,
          size: 17, weight: FontWeight.w600, color: label, height: 1.35),
      titleMedium: style(t.titleMedium,
          size: 15, weight: FontWeight.w600, color: label, height: 1.4),
      titleSmall: style(t.titleSmall,
          size: 14, weight: FontWeight.w600, color: label, height: 1.4),
      bodyLarge: style(t.bodyLarge,
          size: 15, weight: FontWeight.w400, color: label, height: 1.55),
      bodyMedium: style(t.bodyMedium,
          size: 14, weight: FontWeight.w400, color: label, height: 1.55),
      bodySmall: style(t.bodySmall,
          size: 12.5,
          weight: FontWeight.w400,
          color: secondaryLabel,
          height: 1.45),
      labelLarge:
          style(t.labelLarge, size: 14, weight: FontWeight.w600, height: 1.3),
      labelMedium:
          style(t.labelMedium, size: 12, weight: FontWeight.w500, height: 1.3),
      labelSmall:
          style(t.labelSmall, size: 11, weight: FontWeight.w500, height: 1.3),
    );
    final buttonText = textTheme.labelLarge;

    return base.copyWith(
      textTheme: textTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: label,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        toolbarHeight: 56,
        titleSpacing: 16,
        titleTextStyle: textTheme.headlineSmall,
        iconTheme: IconThemeData(color: label, size: 20),
        actionsIconTheme: IconThemeData(color: label, size: 20),
      ),
      cardTheme: CardThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.black.withValues(alpha: 0.10),
        elevation: 0,
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: AppleDesign.shape(AppleDesign.radius2xl),
      ),
      dividerTheme:
          DividerThemeData(color: hairline, thickness: 0.5, space: 0.5),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: primary,
        linearTrackColor: fill,
        circularTrackColor: Colors.transparent,
        linearMinHeight: 3,
        borderRadius: BorderRadius.circular(2),
      ),
      // 入力欄: 風景の上のガラス。選ぶとセージのふち。
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: glassField,
        hintStyle: textTheme.bodyLarge?.copyWith(
            color: dark ? const Color(0xFF6E7E84) : AppleDesign.slate40),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: glassEdge),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: glassEdge),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppleDesign.red),
        ),
      ),
      // 主ボタン: セージ。マウスを乗せると少し濃く、押すとスレート、使えないときは半透明。
      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(40, 40)),
          padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 18)),
          shape: WidgetStatePropertyAll(AppleDesign.shape(12)),
          textStyle: WidgetStatePropertyAll(buttonText),
          elevation: const WidgetStatePropertyAll(0),
          animationDuration: Motion.fast,
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          backgroundColor: WidgetStateProperty.resolveWith((s) {
            if (s.contains(WidgetState.disabled)) {
              return dark
                  ? Colors.white.withValues(alpha: 0.08)
                  : Colors.white.withValues(alpha: 0.45);
            }
            if (s.contains(WidgetState.pressed)) {
              return dark ? AppleDesign.slate80 : AppleDesign.slate;
            }
            if (s.contains(WidgetState.hovered)) return AppleDesign.sageDeep;
            return AppleDesign.sage;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((s) =>
              s.contains(WidgetState.disabled)
                  ? secondaryLabel.withValues(alpha: 0.7)
                  : Colors.white),
        ),
      ),
      // ふちのボタン: ガラスに白い線(参考のゴースト/セカンダリの中間)。
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(40, 40),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          shape: AppleDesign.shape(12),
          side: BorderSide(color: glassEdge),
          backgroundColor: glassField,
          foregroundColor: label,
          textStyle: buttonText,
          animationDuration: Motion.fast,
        ),
      ),
      // 文字だけのボタン: セージの文字。
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(40, 40),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          shape: AppleDesign.shape(10),
          foregroundColor: primary,
          textStyle: buttonText,
          animationDuration: Motion.fast,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(44, 44),
          shape: AppleDesign.shape(12),
          elevation: 0,
          textStyle: buttonText,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(40, 40),
          foregroundColor: label,
          shape: const CircleBorder(),
          animationDuration: Motion.fast,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          backgroundColor: fill,
          selectedBackgroundColor: dark ? AppleDesign.zinc700 : Colors.white,
          selectedForegroundColor: label,
          foregroundColor: label,
          side: BorderSide.none,
          shape: AppleDesign.shape(10),
          textStyle: textTheme.labelMedium,
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: glassField,
        selectedColor: primary,
        secondarySelectedColor: primary,
        checkmarkColor: Colors.white,
        side: BorderSide(color: glassEdge),
        labelStyle: textTheme.labelMedium?.copyWith(color: label),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        shape: const StadiumBorder(),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
        side: BorderSide(color: secondaryLabel, width: 1.5),
        fillColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected) ? primary : Colors.transparent),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: const WidgetStatePropertyAll(Colors.white),
        trackColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? primary : fill),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
        thumbIcon: const WidgetStatePropertyAll(null),
      ),
      sliderTheme: base.sliderTheme.copyWith(
        activeTrackColor: primary,
        inactiveTrackColor: fill,
        thumbColor: Colors.white,
        trackHeight: 4,
        overlayShape: SliderComponentShape.noOverlay,
      ),
      badgeTheme: BadgeThemeData(
        backgroundColor: primary,
        textColor: Colors.white,
        textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
        padding: const EdgeInsets.symmetric(horizontal: 5),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: primary,
        foregroundColor: Colors.white,
        elevation: 0,
        focusElevation: 0,
        hoverElevation: 0,
        highlightElevation: 0,
        shape: const CircleBorder(),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor:
            dark ? AppleDesign.surfaceDark : AppleDesign.groupedLight,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleColor: dark
            ? const Color(0xFFEBEBF5).withValues(alpha: 0.3)
            : const Color(0xFF3C3C43).withValues(alpha: 0.3),
        dragHandleSize: const Size(36, 5),
        modalElevation: 0,
        modalBarrierColor: Colors.black.withValues(alpha: dark ? 0.5 : 0.25),
        shape: const RoundedSuperellipseBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(AppleDesign.radiusXl)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        barrierColor: Colors.black.withValues(alpha: dark ? 0.5 : 0.25),
        titleTextStyle: textTheme.titleMedium,
        contentTextStyle: textTheme.bodyMedium,
        shape: AppleDesign.shape(AppleDesign.radius3xl),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: dark ? AppleDesign.surface2Dark : surface,
        surfaceTintColor: Colors.transparent,
        elevation: 10,
        shadowColor: Colors.black.withValues(alpha: 0.25),
        menuPadding: const EdgeInsets.symmetric(vertical: 6),
        textStyle: textTheme.bodyLarge,
        labelTextStyle: WidgetStatePropertyAll(textTheme.bodyLarge),
        shape: AppleDesign.shape(14),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor:
              WidgetStatePropertyAll(dark ? AppleDesign.surface2Dark : surface),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: WidgetStatePropertyAll(AppleDesign.shape(14)),
          elevation: const WidgetStatePropertyAll(10),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor:
            dark ? const Color(0xFF3A3A3C) : const Color(0xFF1D1D1F),
        contentTextStyle: textTheme.bodyMedium?.copyWith(color: Colors.white),
        actionTextColor:
            dark ? AppleDesign.accentDark : const Color(0xFF64A8FF),
        elevation: 0,
        insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        shape: AppleDesign.shape(16),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: ShapeDecoration(
          color: dark ? const Color(0xFF3A3A3C) : const Color(0xE61D1D1F),
          shape: AppleDesign.shape(8),
        ),
        textStyle: const TextStyle(fontSize: 12, color: Colors.white),
        waitDuration: const Duration(milliseconds: 500),
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        iconColor: primary,
        titleTextStyle: textTheme.bodyLarge,
        subtitleTextStyle: textTheme.bodySmall,
        minVerticalPadding: 10,
        shape: AppleDesign.shape(12),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor:
            dark ? AppleDesign.surfaceDark : AppleDesign.groupedLight,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.horizontal(
              right: Radius.circular(AppleDesign.radius3xl)),
        ),
      ),
      cupertinoOverrideTheme: CupertinoThemeData(
        brightness: brightness,
        primaryColor: primary,
        scaffoldBackgroundColor: scaffold,
        textTheme: family == null
            ? null
            : CupertinoTextThemeData(
                textStyle: TextStyle(
                    fontFamily: family,
                    fontFamilyFallback: fallback,
                    fontSize: 17,
                    color: label),
              ),
      ),
    );
  }
}

/// iOS と同じ横に滑る切り替えで、各ページの下に淡い色の背景を敷く
/// (ページの地は透明にして、ガラスの面が背景を透かすため)。
class _AmbientPageTransitionsBuilder extends PageTransitionsBuilder {
  const _AmbientPageTransitionsBuilder();

  static const _cupertino = CupertinoPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      _cupertino.buildTransitions(route, context, animation, secondaryAnimation,
          AmbientBackground(child: child));
}
