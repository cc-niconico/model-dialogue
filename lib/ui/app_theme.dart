import 'package:material_ui/material_ui.dart';

const canvasColor = Color(0xFFF8F5FC);
const inkColor = Color(0xFF211831);
const mutedColor = Color(0xFF635B76);
const accentColor = Color(0xFF6441A2);
const tintColor = Color(0xFFE7D8FA);
const panelColor = Color(0xFFEFE9F8);
const lineColor = Color(0xFFDAD0E8);

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: accentColor).copyWith(
    primary: accentColor,
    onPrimary: Colors.white,
    onSurface: inkColor,
    onSurfaceVariant: mutedColor,
    surface: canvasColor,
    surfaceContainerLow: panelColor,
    outlineVariant: lineColor,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: canvasColor,
    cardTheme: const CardThemeData(
      elevation: 0,
      color: panelColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(14)),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: canvasColor,
      modalBackgroundColor: canvasColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: canvasColor,
      foregroundColor: inkColor,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: true,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: canvasColor,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: lineColor),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        side: const BorderSide(color: lineColor),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
  );
}
