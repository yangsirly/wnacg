import 'package:flutter/material.dart';

import '../../configs/appearance.dart' show AppAppearanceTheme;

const Color kReaderDarkSheetSurfaceColor = Color(0xF21B1B1D);
const double kReaderDarkSheetTopRadius = 24.0;

/// Builds a high-contrast Material 2 dark [ThemeData] for reader bottom sheets
/// (`_onOpenBrightnessSheet`, `_ChapterDrawerSheet`, `_SettingPanel`, and
/// `_AiReaderPanel`), preserving luminance-checked custom accent colors from
/// [AppAppearanceTheme] and falling back to white when the accent luminance is
/// 0.2 or lower.
ThemeData buildReaderDarkSheetTheme(ThemeData base) {
  final baseScheme = base.colorScheme;
  final hasCustomAccent =
      base.extension<AppAppearanceTheme>()?.accentColor != null;
  final controlAccent =
      hasCustomAccent && baseScheme.primary.computeLuminance() > 0.2
      ? baseScheme.primary
      : Colors.white;
  final onAccent = controlAccent.computeLuminance() > 0.5
      ? Colors.black
      : Colors.white;
  final darkScheme = ColorScheme.dark(
    primary: controlAccent,
    onPrimary: onAccent,
    secondary: controlAccent,
    onSecondary: onAccent,
    surface: const Color(0xFF1A1A1A),
    onSurface: Colors.white,
    onSurfaceVariant: Colors.white70,
  );
  return base.copyWith(
    brightness: Brightness.dark,
    colorScheme: darkScheme,
    textTheme: base.textTheme.apply(
      bodyColor: Colors.white,
      displayColor: Colors.white,
    ),
    iconTheme: const IconThemeData(color: Colors.white),
    listTileTheme: base.listTileTheme.copyWith(
      iconColor: Colors.white,
      textColor: Colors.white,
      subtitleTextStyle: const TextStyle(color: Colors.white70, fontSize: 12),
    ),
    sliderTheme: base.sliderTheme.copyWith(
      activeTrackColor: controlAccent,
      inactiveTrackColor: Colors.white30,
      thumbColor: controlAccent,
      overlayColor: controlAccent.withValues(alpha: 0.24),
      activeTickMarkColor: Colors.transparent,
      inactiveTickMarkColor: Colors.transparent,
      valueIndicatorColor: const Color(0xFF2B2B2B),
      valueIndicatorTextStyle: const TextStyle(color: Colors.white),
    ),
    switchTheme: base.switchTheme.copyWith(
      thumbColor: WidgetStateProperty.resolveWith<Color>((states) {
        if (states.contains(WidgetState.disabled)) {
          return Colors.white38;
        }
        return states.contains(WidgetState.selected)
            ? controlAccent
            : Colors.white70;
      }),
      trackColor: WidgetStateProperty.resolveWith<Color>((states) {
        if (states.contains(WidgetState.disabled)) {
          return Colors.white12;
        }
        return states.contains(WidgetState.selected)
            ? controlAccent.withValues(alpha: 0.45)
            : Colors.white24;
      }),
    ),
    chipTheme: base.chipTheme.copyWith(
      brightness: Brightness.dark,
      backgroundColor: const Color(0xFF2A2A2C),
      selectedColor: controlAccent,
      disabledColor: const Color(0xFF232326),
      secondarySelectedColor: controlAccent,
      labelStyle: const TextStyle(color: Colors.white),
      secondaryLabelStyle: TextStyle(
        color: onAccent,
        fontWeight: FontWeight.w500,
      ),
      side: const BorderSide(color: Colors.white24),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: controlAccent,
        foregroundColor: onAccent,
        disabledBackgroundColor: Colors.white12,
        disabledForegroundColor: Colors.white38,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: controlAccent,
        disabledForegroundColor: Colors.white38,
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: controlAccent,
      circularTrackColor: Colors.white24,
    ),
  );
}

/// Consistent [ButtonStyle] for [SegmentedButton] controls inside reader dark
/// sheets, with clear visual distinction for selected, unselected, and disabled
/// states.
ButtonStyle buildReaderDarkSegmentedButtonStyle(ColorScheme scheme) {
  return ButtonStyle(
    foregroundColor: WidgetStateProperty.resolveWith<Color>((states) {
      if (states.contains(WidgetState.disabled)) {
        return states.contains(WidgetState.selected)
            ? Colors.white54
            : Colors.white38;
      }
      if (states.contains(WidgetState.selected)) {
        return scheme.onPrimary;
      }
      return Colors.white;
    }),
    backgroundColor: WidgetStateProperty.resolveWith<Color>((states) {
      if (states.contains(WidgetState.disabled)) {
        return states.contains(WidgetState.selected)
            ? Colors.white12
            : Colors.white.withValues(alpha: 0.04);
      }
      if (states.contains(WidgetState.selected)) {
        return scheme.primary;
      }
      return Colors.white12;
    }),
    side: WidgetStateProperty.resolveWith<BorderSide>((states) {
      if (states.contains(WidgetState.disabled)) {
        return const BorderSide(color: Colors.white12);
      }
      return const BorderSide(color: Colors.white30);
    }),
  );
}

/// Shared modal presentation helper for comic reader dark bottom sheets so
/// every sheet uses a transparent barrier-free surface, zero elevation, and
/// full-width constraints on wide and landscape viewports.
Future<T?> showReaderDarkBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool isDismissible = true,
  bool enableDrag = true,
  bool useRootNavigator = false,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    useRootNavigator: useRootNavigator,
    backgroundColor: Colors.transparent,
    elevation: 0,
    constraints: const BoxConstraints(maxWidth: double.infinity),
    builder: builder,
  );
}

/// Shared dark-sheet chrome wrapper used by comic reader modal bottom sheets
/// (`_onOpenBrightnessSheet`, `_ChapterDrawerSheet`, `_SettingPanel`, and
/// `_AiReaderPanel`).
class ReaderDarkSheetChrome extends StatelessWidget {
  final Widget child;
  final Key? dragHandleKey;
  final bool expandChild;

  const ReaderDarkSheetChrome({
    super.key,
    required this.child,
    this.dragHandleKey,
    this.expandChild = false,
  });

  @override
  Widget build(BuildContext context) {
    final sheetTheme = buildReaderDarkSheetTheme(Theme.of(context));
    return Theme(
      data: sheetTheme,
      child: Material(
        color: kReaderDarkSheetSurfaceColor,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(kReaderDarkSheetTopRadius),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: expandChild ? MainAxisSize.max : MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 6),
                child: Center(
                  child: Container(
                    key: dragHandleKey,
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white38,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              ),
              if (expandChild)
                Expanded(child: child)
              else
                Flexible(child: child),
            ],
          ),
        ),
      ),
    );
  }
}
