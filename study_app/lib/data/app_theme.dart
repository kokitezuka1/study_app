import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../widgets/apple_design.dart';

/// Apple HIGに沿ったアプリ共通テーマ。
///
/// 背景はzinc-50 / zinc-950、文字はzinc-900 / zinc-100(補助はzinc-500 / zinc-400)、
/// 境界線は黒5% / 白10%、カード・シートは大きめの角丸、字間はやや詰める。
class AppTheme {
  static const _iosBlue = Color(0xFF007AFF);
  static const _iosBlueDark = Color(0xFF0A84FF);

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final primary = dark ? _iosBlueDark : _iosBlue;
    final scaffold = dark ? AppleDesign.zinc950 : AppleDesign.zinc50;
    final surface = dark ? AppleDesign.zinc900 : Colors.white;
    final grouped = dark ? const Color(0xFF27272A) : AppleDesign.zinc100;
    final outline = dark
        ? Colors.white.withValues(alpha: 0.10)
        : Colors.black.withValues(alpha: 0.05);
    final label = dark ? AppleDesign.zinc100 : AppleDesign.zinc900;
    final secondaryLabel = dark ? AppleDesign.zinc400 : AppleDesign.zinc500;

    final scheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: brightness,
    ).copyWith(
      primary: primary,
      secondary: primary,
      surface: surface,
      onSurface: label,
      onSurfaceVariant: secondaryLabel,
      surfaceContainerLowest: scaffold,
      surfaceContainerLow: surface,
      surfaceContainer: surface,
      surfaceContainerHigh: grouped,
      surfaceContainerHighest: grouped,
      outline: outline,
      outlineVariant: outline,
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: scaffold,
      canvasColor: surface,
      splashFactory: InkRipple.splashFactory,
      splashColor: primary.withValues(alpha: 0.07),
      highlightColor: primary.withValues(alpha: 0.04),
      hoverColor: primary.withValues(alpha: 0.06),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
        },
      ),
    );

    // tracking-tight: すべての文字の字間を -0.025em 詰める。
    TextStyle? tight(TextStyle? style, {FontWeight? weight, Color? color}) =>
        style?.copyWith(
          letterSpacing: AppleDesign.tracking(style.fontSize ?? 14),
          fontWeight: weight,
          color: color,
        );
    final t = base.textTheme;
    final textTheme = t.copyWith(
      displayLarge: tight(t.displayLarge, color: label),
      displayMedium: tight(t.displayMedium, color: label),
      displaySmall: tight(t.displaySmall, color: label),
      headlineLarge:
          tight(t.headlineLarge, weight: FontWeight.w600, color: label),
      headlineMedium:
          tight(t.headlineMedium, weight: FontWeight.w600, color: label),
      // 見出し: text-2xl font-semibold
      headlineSmall: tight(
        t.headlineSmall?.copyWith(fontSize: 24),
        weight: FontWeight.w600,
        color: label,
      ),
      titleLarge: tight(t.titleLarge, weight: FontWeight.w600, color: label),
      titleMedium: tight(t.titleMedium, weight: FontWeight.w600, color: label),
      titleSmall: tight(t.titleSmall, weight: FontWeight.w600, color: label),
      bodyLarge: tight(t.bodyLarge, color: label),
      bodyMedium: tight(t.bodyMedium, color: label),
      // サブテキスト: text-sm font-normal zinc-500
      bodySmall: tight(t.bodySmall, color: secondaryLabel),
      labelLarge: tight(t.labelLarge),
      labelMedium: tight(t.labelMedium),
      labelSmall: tight(t.labelSmall),
    );

    return base.copyWith(
      textTheme: textTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: scaffold,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        toolbarHeight: 58,
        titleTextStyle: base.textTheme.titleLarge?.copyWith(
          color: scheme.onSurface,
          fontWeight: FontWeight.w700,
        ),
        iconTheme: IconThemeData(color: primary, size: 22),
        actionsIconTheme: IconThemeData(color: primary, size: 22),
      ),
      cardTheme: CardThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppleDesign.radius3xl),
          side: BorderSide(color: outline),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: outline,
        thickness: 0.5,
        space: 0.5,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: grouped,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: primary, width: 1.5),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(44, 44),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(44, 44),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(44, 44),
          foregroundColor: primary,
          shape: const CircleBorder(),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: grouped,
        selectedColor: primary.withValues(alpha: 0.16),
        side: BorderSide.none,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: primary,
        foregroundColor: Colors.white,
        elevation: 3,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        modalElevation: 8,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
              top: Radius.circular(AppleDesign.radius3xl)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 12,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppleDesign.radius3xl),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppleDesign.radius2xl),
          side: BorderSide(color: outline),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor:
            dark ? const Color(0xFF2C2C2E) : const Color(0xFF3A3A3C),
        contentTextStyle: const TextStyle(color: Colors.white),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        iconColor: primary,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}
