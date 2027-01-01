import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';
import 'appearance.dart';

/// Wraps a [PageTransitionsBuilder] and skips route transition motion when
/// reduced animations are requested by the system or in Appearance settings.
class MotionAwarePageTransitionsBuilder extends PageTransitionsBuilder {
  final PageTransitionsBuilder delegate;

  const MotionAwarePageTransitionsBuilder({required this.delegate});

  @override
  Duration get transitionDuration => delegate.transitionDuration;

  @override
  Duration get reverseTransitionDuration => delegate.reverseTransitionDuration;

  @override
  DelegatedTransitionBuilder? get delegatedTransition {
    final inner = delegate.delegatedTransition;
    if (inner == null) {
      return null;
    }
    return (
      BuildContext context,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
      bool allowSnapshotting,
      Widget? child,
    ) {
      if (appShouldReduceMotion(context)) {
        return child;
      }
      return inner(
        context,
        animation,
        secondaryAnimation,
        allowSnapshotting,
        child,
      );
    };
  }

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (appShouldReduceMotion(context)) {
      return child;
    }
    return delegate.buildTransitions(
      route,
      context,
      animation,
      secondaryAnimation,
      child,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MotionAwarePageTransitionsBuilder && delegate == other.delegate;

  @override
  int get hashCode => delegate.hashCode;
}

const appPageTransitionsTheme = PageTransitionsTheme(
  builders: {
    TargetPlatform.android: MotionAwarePageTransitionsBuilder(
      delegate: FadeUpwardsPageTransitionsBuilder(),
    ),
    TargetPlatform.fuchsia: MotionAwarePageTransitionsBuilder(
      delegate: FadeUpwardsPageTransitionsBuilder(),
    ),
    TargetPlatform.linux: MotionAwarePageTransitionsBuilder(
      delegate: FadeUpwardsPageTransitionsBuilder(),
    ),
    TargetPlatform.windows: MotionAwarePageTransitionsBuilder(
      delegate: FadeUpwardsPageTransitionsBuilder(),
    ),
    TargetPlatform.iOS: MotionAwarePageTransitionsBuilder(
      delegate: CupertinoPageTransitionsBuilder(),
    ),
    TargetPlatform.macOS: MotionAwarePageTransitionsBuilder(
      delegate: CupertinoPageTransitionsBuilder(),
    ),
  },
);

SnackBarThemeData _buildSnackBarTheme({
  required Color backgroundColor,
  required Color actionTextColor,
}) => SnackBarThemeData(
  backgroundColor: backgroundColor,
  contentTextStyle: const TextStyle(color: Colors.white),
  actionTextColor: actionTextColor,
  disabledActionTextColor: Colors.white54,
);

const _appCardTheme = CardThemeData(clipBehavior: Clip.antiAlias);

ColorScheme _buildClassicColorScheme({
  required Color seedColor,
  required Brightness brightness,
  required Color primary,
  required Color onPrimary,
  required Color secondary,
  required Color onSecondary,
  required Color onSurfaceVariant,
}) {
  final base = brightness == Brightness.dark
      ? const ColorScheme.dark()
      : const ColorScheme.light();
  final seeded = ColorScheme.fromSeed(
    seedColor: seedColor,
    brightness: brightness,
  );
  return base.copyWith(
    primary: primary,
    onPrimary: onPrimary,
    primaryContainer: seeded.primaryContainer,
    onPrimaryContainer: seeded.onPrimaryContainer,
    secondary: secondary,
    onSecondary: onSecondary,
    secondaryContainer: seeded.secondaryContainer,
    onSecondaryContainer: seeded.onSecondaryContainer,
    surfaceContainerLowest: seeded.surfaceContainerLowest,
    surfaceContainerLow: seeded.surfaceContainerLow,
    surfaceContainer: seeded.surfaceContainer,
    surfaceContainerHigh: seeded.surfaceContainerHigh,
    surfaceContainerHighest: seeded.surfaceContainerHighest,
    onSurfaceVariant: onSurfaceVariant,
  );
}

final _origin = ThemeData.light(useMaterial3: false).copyWith(
  cardTheme: _appCardTheme,
  colorScheme: _buildClassicColorScheme(
    seedColor: Colors.blue.shade700,
    brightness: Brightness.light,
    primary: Colors.blue.shade700,
    onPrimary: Colors.white,
    secondary: Colors.blue.shade700,
    onSecondary: Colors.white,
    onSurfaceVariant: const Color(0xFF595959),
  ),
  primaryColor: Colors.blue.shade700,
  pageTransitionsTheme: appPageTransitionsTheme,
  snackBarTheme: _buildSnackBarTheme(
    backgroundColor: const Color(0xFF2B2B2B),
    actionTextColor: Colors.white,
  ),
);

final _pink = ThemeData.light(useMaterial3: false).copyWith(
  brightness: Brightness.light,
  cardTheme: _appCardTheme,
  colorScheme: _buildClassicColorScheme(
    seedColor: Colors.pink.shade700,
    brightness: Brightness.light,
    primary: Colors.pink.shade700,
    onPrimary: Colors.white,
    secondary: Colors.pink.shade700,
    onSecondary: Colors.white,
    onSurfaceVariant: const Color(0xFF594045),
  ),
  listTileTheme: ListTileThemeData(
    selectedTileColor: Colors.black.withValues(alpha: 0.05),
    selectedColor: Colors.black87,
  ),
  appBarTheme: AppBarTheme(
    systemOverlayStyle: SystemUiOverlayStyle.light,
    backgroundColor: Colors.pink.shade700,
    foregroundColor: Colors.white,
    iconTheme: const IconThemeData(color: Colors.white),
    actionsIconTheme: const IconThemeData(color: Colors.white),
  ),
  bottomNavigationBarTheme: BottomNavigationBarThemeData(
    selectedItemColor: Colors.pink.shade700,
    unselectedItemColor: Colors.grey.shade700,
  ),
  dividerColor: Colors.grey.shade200,
  pageTransitionsTheme: appPageTransitionsTheme,
  snackBarTheme: _buildSnackBarTheme(
    backgroundColor: const Color(0xFF2B2B2B),
    actionTextColor: Colors.pink.shade100,
  ),
  primaryColor: Colors.pink.shade700,
  textSelectionTheme: TextSelectionThemeData(
    cursorColor: Colors.pink.shade700,
    selectionColor: Colors.pink.shade300.withAlpha(150),
    selectionHandleColor: Colors.pink.shade700,
  ),
  inputDecorationTheme: InputDecorationTheme(
    focusedBorder: UnderlineInputBorder(
      borderSide: BorderSide(color: Colors.pink.shade700),
    ),
  ),
);

final _dark = ThemeData.dark(useMaterial3: false).copyWith(
  brightness: Brightness.dark,
  cardTheme: _appCardTheme,
  colorScheme: _buildClassicColorScheme(
    seedColor: Colors.pink.shade200,
    brightness: Brightness.dark,
    primary: Colors.pink.shade200,
    onPrimary: const Color(0xFF1F1F1F),
    secondary: Colors.pink.shade200,
    onSecondary: const Color(0xFF1F1F1F),
    onSurfaceVariant: const Color(0xFFBDBDBD),
  ),
  listTileTheme: const ListTileThemeData(
    selectedTileColor: Color(0x1FFFFFFF),
    selectedColor: Colors.white,
  ),
  appBarTheme: const AppBarTheme(
    systemOverlayStyle: SystemUiOverlayStyle.light,
    backgroundColor: Color(0xFF1E1E1E),
    foregroundColor: Colors.white,
    iconTheme: IconThemeData(color: Colors.white),
  ),
  bottomNavigationBarTheme: BottomNavigationBarThemeData(
    selectedItemColor: Colors.white,
    unselectedItemColor: Colors.grey.shade300,
    backgroundColor: Colors.grey.shade900,
  ),
  pageTransitionsTheme: appPageTransitionsTheme,
  snackBarTheme: _buildSnackBarTheme(
    backgroundColor: const Color(0xFF2B2B2B),
    actionTextColor: Colors.pink.shade100,
  ),
  primaryColor: Colors.pink.shade200,
  textSelectionTheme: TextSelectionThemeData(
    cursorColor: Colors.pink.shade200,
    selectionColor: Colors.pink.shade300.withAlpha(150),
    selectionHandleColor: Colors.pink.shade300.withAlpha(200),
  ),
  inputDecorationTheme: InputDecorationTheme(
    focusedBorder: UnderlineInputBorder(
      borderSide: BorderSide(color: Colors.pink.shade200),
    ),
  ),
);

ThemeData _buildNeutralTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final background = dark ? Colors.black : Colors.white;
  final foreground = dark ? Colors.white : Colors.black;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xFF777777),
        brightness: brightness,
        dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
      ).copyWith(
        primary: foreground,
        onPrimary: background,
        surface: background,
        onSurface: foreground,
        onSurfaceVariant: dark
            ? const Color(0xFFBDBDBD)
            : const Color(0xFF595959),
      );
  return ThemeData(
    useMaterial3: false,
    cardTheme: _appCardTheme,
    colorScheme: scheme,
    scaffoldBackgroundColor: background,
    appBarTheme: AppBarTheme(
      backgroundColor: background,
      foregroundColor: foreground,
      systemOverlayStyle: dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
    ),
    pageTransitionsTheme: appPageTransitionsTheme,
    snackBarTheme: _buildSnackBarTheme(
      backgroundColor: const Color(0xFF2B2B2B),
      actionTextColor: Colors.white,
    ),
  );
}

final _neutralLight = _buildNeutralTheme(Brightness.light);
final _neutralDark = _buildNeutralTheme(Brightness.dark);
const _neutralPresetCode = 'monochrome';
const _neutralPresetLabel = '默认黑白';
const _originPresetCode = 'origin';
const _originPresetLabel = '经典浅色';
const _pinkPresetCode = 'pink';
const _pinkPresetLabel = '樱花粉';
const _darkPresetCode = 'dark';
const _darkPresetLabel = '经典深色';
const _propertyNameMode = 'theme.mode';
const _propertyNameLight = 'theme.light';
const _propertyNameDark = 'theme.dark';
const _themeModeSystemCode = 'system';
const _themeModeLightCode = 'light';
const _themeModeDarkCode = 'dark';
ThemeMode _themeMode = ThemeMode.system;
String _themeLight = '', _themeDark = '';

ThemeMode parseThemeModeCode(String code) {
  switch (code.trim().toLowerCase()) {
    case _themeModeLightCode:
      return ThemeMode.light;
    case _themeModeDarkCode:
      return ThemeMode.dark;
    case _themeModeSystemCode:
    default:
      return ThemeMode.system;
  }
}

String themeModeCode(ThemeMode mode) {
  switch (mode) {
    case ThemeMode.light:
      return _themeModeLightCode;
    case ThemeMode.dark:
      return _themeModeDarkCode;
    case ThemeMode.system:
      return _themeModeSystemCode;
  }
}

String themeModeDisplayName(ThemeMode mode) {
  switch (mode) {
    case ThemeMode.system:
      return '跟随系统';
    case ThemeMode.light:
      return '浅色';
    case ThemeMode.dark:
      return '深色';
  }
}

ThemeMode get themeMode => _themeMode;

Future<void> setThemeMode(ThemeMode mode) async {
  await methods.saveProperty(k: _propertyNameMode, v: themeModeCode(mode));
  _themeMode = mode;
  themeEvent.value++;
}

bool _isNeutralPreset(String code) =>
    code.isEmpty || code == _neutralPresetCode;

/// Maps persisted theme preset codes to localized Chinese display names while
/// safely falling back to the raw code for unknown legacy values.
String themeDisplayName(String code) {
  if (_isNeutralPreset(code)) return _neutralPresetLabel;
  switch (code) {
    case _originPresetCode:
      return _originPresetLabel;
    case _pinkPresetCode:
      return _pinkPresetLabel;
    case _darkPresetCode:
      return _darkPresetLabel;
    default:
      return code;
  }
}

Future<void> initTheme() async {
  _themeMode = parseThemeModeCode(
    await methods.loadProperty(k: _propertyNameMode),
  );
  _themeLight = await methods.loadProperty(k: _propertyNameLight);
  _themeDark = await methods.loadProperty(k: _propertyNameDark);
  await loadAppearance();
  themeEvent.value++;
}

ThemeData? get lightTheme =>
    _applyAppearance(_themeByCode(_themeLight, darkSlot: false));

ThemeData? get darkTheme =>
    _applyAppearance(_themeByCode(_themeDark, darkSlot: true));

bool get simpleModeEnabled => appearance.simpleMode;

bool appShouldReduceMotion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ||
    (Theme.of(context).extension<AppAppearanceTheme>()?.reduceAnimations ??
        appearance.reduceAnimations);

/// The rewritten navigation is neutral unless the user sets a custom accent.
Color appAccentColor(BuildContext context) {
  final theme = Theme.of(context);
  return theme.extension<AppAppearanceTheme>()?.accentColor == null
      ? theme.colorScheme.onSurface
      : theme.colorScheme.primary;
}

ThemeData? _applyAppearance(ThemeData? base) {
  if (base == null) return null;
  final settings = appearance;
  final accent = settings.accentColor;
  final applyPureBlack =
      settings.pureBlackDarkMode && base.brightness == Brightness.dark;
  if (accent == null &&
      !settings.reduceAnimations &&
      !settings.simpleMode &&
      !settings.pureBlackDarkMode) {
    return base;
  }
  final extensions = base.extensions.values.followedBy(<AppAppearanceTheme>[
    settings,
  ]);
  var resolved = base.copyWith(extensions: extensions);
  if (accent != null) {
    final seeded = ColorScheme.fromSeed(
      seedColor: accent,
      brightness: base.brightness,
    );
    final isChromaticPreset =
        identical(base, _origin) || identical(base, _pink);
    final onPrimaryIsLight =
        ThemeData.estimateBrightnessForColor(seeded.onPrimary) ==
        Brightness.light;
    final updatedAppBarTheme = isChromaticPreset
        ? base.appBarTheme.copyWith(
            backgroundColor: seeded.primary,
            foregroundColor: seeded.onPrimary,
            iconTheme: IconThemeData(color: seeded.onPrimary),
            actionsIconTheme: IconThemeData(color: seeded.onPrimary),
            systemOverlayStyle: onPrimaryIsLight
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark,
          )
        : base.appBarTheme;
    final snackActionColor = base.brightness == Brightness.dark
        ? seeded.primary
        : seeded.inversePrimary;
    resolved = resolved.copyWith(
      colorScheme: resolved.colorScheme.copyWith(
        primary: seeded.primary,
        onPrimary: seeded.onPrimary,
        primaryContainer: seeded.primaryContainer,
        onPrimaryContainer: seeded.onPrimaryContainer,
        secondary: seeded.secondary,
        onSecondary: seeded.onSecondary,
        secondaryContainer: seeded.secondaryContainer,
        onSecondaryContainer: seeded.onSecondaryContainer,
      ),
      primaryColor: seeded.primary,
      appBarTheme: updatedAppBarTheme,
      bottomNavigationBarTheme: resolved.bottomNavigationBarTheme.copyWith(
        selectedItemColor: seeded.primary,
      ),
      inputDecorationTheme: resolved.inputDecorationTheme.copyWith(
        focusedBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: seeded.primary),
        ),
      ),
      snackBarTheme: resolved.snackBarTheme.copyWith(
        actionTextColor: snackActionColor,
      ),
      textSelectionTheme: resolved.textSelectionTheme.copyWith(
        cursorColor: seeded.primary,
        selectionColor: seeded.primary.withValues(alpha: 0.24),
        selectionHandleColor: seeded.primary,
      ),
    );
  }
  if (applyPureBlack) {
    final cardShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(4),
      side: const BorderSide(color: Color(0x26FFFFFF), width: 0.75),
    );
    final dialogShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(4),
      side: const BorderSide(color: Color(0x2EFFFFFF), width: 0.75),
    );
    resolved = resolved.copyWith(
      scaffoldBackgroundColor: Colors.black,
      canvasColor: Colors.black,
      cardColor: Colors.black,
      colorScheme: resolved.colorScheme.copyWith(
        surface: Colors.black,
        surfaceContainerLowest: Colors.black,
        surfaceContainerLow: Colors.black,
        surfaceContainer: const Color(0xFF050505),
        surfaceContainerHigh: const Color(0xFF0A0A0A),
        surfaceContainerHighest: const Color(0xFF101010),
      ),
      appBarTheme: resolved.appBarTheme.copyWith(backgroundColor: Colors.black),
      bottomNavigationBarTheme: resolved.bottomNavigationBarTheme.copyWith(
        backgroundColor: Colors.black,
      ),
      bottomSheetTheme: resolved.bottomSheetTheme.copyWith(
        backgroundColor: Colors.black,
        modalBackgroundColor: Colors.black,
      ),
      cardTheme: resolved.cardTheme.copyWith(
        color: Colors.black,
        shape: cardShape,
      ),
      dialogTheme: resolved.dialogTheme.copyWith(
        backgroundColor: Colors.black,
        shape: dialogShape,
      ),
    );
  }
  return resolved;
}

ThemeData? _themeByCode(String code, {required bool darkSlot}) {
  if (_isNeutralPreset(code)) return darkSlot ? _neutralDark : _neutralLight;
  if (code == 'pink') return _pink;
  if (code == 'dark') return _dark;
  if (code == 'origin') return _origin;
  return null;
}

final ValueNotifier<int> themeEvent = ValueNotifier<int>(0);

const Key settingsThemeModeKey = Key('SETTINGS_THEME_MODE_ENTRY');
const Key settingsLightThemeKey = Key('SETTINGS_LIGHT_THEME_ENTRY');
const Key settingsDarkThemeKey = Key('SETTINGS_DARK_THEME_ENTRY');

Widget themeModeSetting() {
  return StatefulBuilder(
    builder: (context, setState) {
      return ListTile(
        key: settingsThemeModeKey,
        title: const Text('主题模式'),
        subtitle: Text(themeModeDisplayName(_themeMode)),
        onTap: () async {
          final choice = await chooseMapDialog<ThemeMode>(
            context,
            title: '选择主题模式',
            currentValue: _themeMode,
            values: const {
              '跟随系统': ThemeMode.system,
              '浅色': ThemeMode.light,
              '深色': ThemeMode.dark,
            },
          );
          if (choice == null || !context.mounted) return;
          await setThemeMode(choice);
          if (context.mounted) setState(() {});
        },
      );
    },
  );
}

Widget lightThemeSetting() => _themeSetting(darkSlot: false);

Widget darkThemeSetting() => _themeSetting(darkSlot: true);

Widget _themeSetting({required bool darkSlot}) {
  return StatefulBuilder(
    builder: (context, setState) {
      final code = darkSlot ? _themeDark : _themeLight;
      return ListTile(
        key: darkSlot ? settingsDarkThemeKey : settingsLightThemeKey,
        title: Text(darkSlot ? '深色模式主题' : '浅色模式主题'),
        subtitle: Text(themeDisplayName(code)),
        onTap: () async {
          final choice = await chooseMapDialog<String>(
            context,
            title: darkSlot ? '选择深色模式主题' : '选择浅色模式主题',
            currentValue: _isNeutralPreset(code) ? _neutralPresetCode : code,
            values: darkSlot
                ? const {
                    _neutralPresetLabel: _neutralPresetCode,
                    _darkPresetLabel: _darkPresetCode,
                  }
                : const {
                    _neutralPresetLabel: _neutralPresetCode,
                    _originPresetLabel: _originPresetCode,
                    _pinkPresetLabel: _pinkPresetCode,
                  },
          );
          if (choice == null || !context.mounted) return;
          // Empty means the slot's default. Do not rewrite any saved choice
          // during load, or treat cancelling the dialog as a reset.
          final stored = choice == _neutralPresetCode ? '' : choice;
          await methods.saveProperty(
            k: darkSlot ? _propertyNameDark : _propertyNameLight,
            v: stored,
          );
          if (darkSlot) {
            _themeDark = stored;
          } else {
            _themeLight = stored;
          }
          if (context.mounted) {
            final activeBrightness = Theme.of(context).brightness;
            final editedInactiveSlot =
                (darkSlot && activeBrightness != Brightness.dark) ||
                (!darkSlot && activeBrightness != Brightness.light);
            setState(() {});
            if (editedInactiveSlot) {
              defaultToast(
                context,
                darkSlot ? '已保存深色模式主题，将在深色模式下生效' : '已保存浅色模式主题，将在浅色模式下生效',
              );
            }
          }
          themeEvent.value++;
        },
      );
    },
  );
}

const Key settingsPureBlackDarkModeKey = Key(
  'SETTINGS_PURE_BLACK_DARK_MODE_SWITCH',
);
const Key settingsAccentColorKey = Key('SETTINGS_ACCENT_COLOR_ENTRY');
const Key settingsSimpleModeKey = Key('SETTINGS_SIMPLE_MODE_SWITCH');
const Key settingsReduceAnimationsKey = Key(
  'SETTINGS_REDUCE_ANIMATIONS_SWITCH',
);

Widget pureBlackDarkModeSetting() => _AppearanceSwitch(
  tileKey: settingsPureBlackDarkModeKey,
  title: '纯黑深色模式',
  subtitle: '深色模式下使用纯黑背景，适配 OLED 屏幕',
  currentValue: () => appearance.pureBlackDarkMode,
  save: savePureBlackDarkMode,
);

Widget simpleModeSetting() => _AppearanceSwitch(
  tileKey: settingsSimpleModeKey,
  title: '简洁模式',
  subtitle: '减少装饰，保留原有功能',
  currentValue: () => appearance.simpleMode,
  save: saveSimpleMode,
);

Widget reduceAnimationsSetting() => _AppearanceSwitch(
  tileKey: settingsReduceAnimationsKey,
  title: '减少动画',
  subtitle: '减少页面切换动画，始终遵循系统的减少动画偏好',
  currentValue: () => appearance.reduceAnimations,
  save: saveReduceAnimations,
);

Widget customAccentColorSetting() => const _AccentColorTile();

class _AppearanceSwitch extends StatefulWidget {
  final Key tileKey;
  final String title;
  final String subtitle;
  final bool Function() currentValue;
  final Future<void> Function(bool) save;

  const _AppearanceSwitch({
    required this.tileKey,
    required this.title,
    required this.subtitle,
    required this.currentValue,
    required this.save,
  });

  @override
  State<_AppearanceSwitch> createState() => _AppearanceSwitchState();
}

class _AppearanceSwitchState extends State<_AppearanceSwitch> {
  bool _saving = false;

  Future<void> _change(bool value) async {
    setState(() => _saving = true);
    try {
      await widget.save(value);
      themeEvent.value++;
    } catch (_) {
      if (mounted) defaultToast(context, '保存外观设置失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SwitchListTile.adaptive(
      key: widget.tileKey,
      dense: true,
      title: Text(widget.title),
      subtitle: Text(widget.subtitle),
      value: widget.currentValue(),
      onChanged: _saving ? null : _change,
    );
  }
}

class _AccentColorTile extends StatefulWidget {
  const _AccentColorTile();

  @override
  State<_AccentColorTile> createState() => _AccentColorTileState();
}

class _AccentColorTileState extends State<_AccentColorTile> {
  bool _busy = false;

  Future<void> _change({required bool reset}) async {
    setState(() => _busy = true);
    try {
      final chosen = reset
          ? null
          : await showColorPickerDialog(
              context,
              initial:
                  appearance.accentColor ??
                  Theme.of(context).colorScheme.primary,
              title: '自定义强调色',
            );
      if (!mounted || (!reset && chosen == null)) return;
      await saveAccentColor(chosen);
      themeEvent.value++;
    } catch (_) {
      if (mounted) defaultToast(context, '保存外观设置失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = appearance.accentColor;
    final colorScheme = Theme.of(context).colorScheme;
    final swatchColor = accent ?? colorScheme.primary;
    return ListTile(
      key: settingsAccentColorKey,
      title: const Text('自定义强调色'),
      subtitle: Text(accent == null ? '使用默认强调色' : accentHex(accent)),
      onTap: _busy ? null : () => _change(reset: false),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            key: const ValueKey<String>('settings_accent_color_swatch'),
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              color: swatchColor,
              shape: BoxShape.circle,
              border: Border.all(
                color: colorScheme.onSurface.withValues(alpha: 0.65),
                width: 1.5,
              ),
            ),
          ),
          if (accent != null)
            IconButton(
              tooltip: '恢复默认强调色',
              onPressed: _busy ? null : () => _change(reset: true),
              icon: const Icon(Icons.restart_alt),
            ),
        ],
      ),
    );
  }
}
