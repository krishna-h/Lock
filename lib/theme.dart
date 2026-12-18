import 'package:flutter/material.dart';

class AppColors {
  static const background = Color(0xFF0B0E1A);
  static const surface = Color(0xFF161A2E);
  static const accent = Color(0xFF7C6CFF);
  static const accent2 = Color(0xFF4FC3F7);
  static const error = Color(0xFFFF6B81);

  static const gradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF1B1446), Color(0xFF0B0E1A), Color(0xFF0A2238)],
  );

  static const accentGradient = LinearGradient(colors: [accent, accent2]);
}

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.accent,
    brightness: Brightness.dark,
    surface: AppColors.surface,
    primary: AppColors.accent,
    error: AppColors.error,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.background,
    appBarTheme: const AppBarTheme(backgroundColor: AppColors.background, elevation: 0, centerTitle: false),
    dialogTheme: DialogThemeData(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: AppColors.surface,
      contentTextStyle: const TextStyle(color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
  );
}
