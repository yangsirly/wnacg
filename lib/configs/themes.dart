import 'package:event/event.dart';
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

final _origin = ThemeData.light(useMaterial3: false).copyWith(
  cardTheme: _appCardTheme,
  pageTransitionsTheme: appPageTransitionsTheme,
  snackBarTheme: _buildSnackBarTheme(
    backgroundColor: const Color(0xFF2B2B2B),
    actionTextColor: Colors.white,
  ),
);

final _pink = ThemeData.light(useMaterial3: false).copyWith(
  brightness: Brightness.light,
  cardTheme: _appCardTheme,
  colorScheme: ColorScheme.light(secondary: Colors.pink.shade200),
  listTileTheme: ListTileThemeData(
    selectedTileColor: Colors.black.withValues(alpha: 0.05),
    selectedColor: Colors.black87,
  ),
  appBarTheme: AppBarTheme(
    systemOverlayStyle: SystemUiOverlayStyle.light,
    backgroundColor: Colors.pink.shade200,
    foregroundColor: Colors.white,
    iconTheme: const IconThemeData(color: Colors.white),
    actionsIconTheme: const IconThemeData(color: Colors.white),
  ),
  bottomNavigationBarTheme: BottomNavigationBarThemeData(
    selectedItemColor: Colors.pink[300],
    unselectedItemColor: Colors.grey[500],
  ),
  dividerColor: Colors.grey.shade200,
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

final _dark = ThemeData.dark(useMaterial3: false).copyWith(
  brightness: Brightness.dark,
  cardTheme: _appCardTheme,
  colorScheme: ColorScheme.dark(secondary: Colors.pink.shade200),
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
const _propertyNameLight = 'theme.light';
const _propertyNameDark = 'theme.dark';
String _themeLight = '', _themeDark = '';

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

Future initTheme() async {
  _themeLight = await methods.loadProperty(k: _propertyNameLight);
  _themeDark = await methods.loadProperty(k: _propertyNameDark);
  await loadAppearance();
  themeEvent.broadcast();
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
  if (accent == null && !settings.reduceAnimations && !settings.simpleMode) {
    return base;
  }
  final extensions = base.extensions.values.followedBy(<AppAppearanceTheme>[
    settings,
  ]);
  if (accent == null) return base.copyWith(extensions: extensions);
  final seeded = ColorScheme.fromSeed(
    seedColor: accent,
    brightness: base.brightness,
  );
  return base.copyWith(
    colorScheme: base.colorScheme.copyWith(
      primary: seeded.primary,
      onPrimary: seeded.onPrimary,
      secondary: seeded.secondary,
      onSecondary: seeded.onSecondary,
    ),
    textSelectionTheme: base.textSelectionTheme.copyWith(
      cursorColor: seeded.primary,
      selectionColor: seeded.primary.withValues(alpha: 0.24),
      selectionHandleColor: seeded.primary,
    ),
    extensions: extensions,
  );
}

ThemeData? _themeByCode(String code, {required bool darkSlot}) {
  if (_isNeutralPreset(code)) return darkSlot ? _neutralDark : _neutralLight;
  if (code == 'pink') return _pink;
  if (code == 'dark') return _dark;
  if (code == 'origin') return _origin;
  return null;
}

Event themeEvent = Event();

Widget lightThemeSetting() => _themeSetting(darkSlot: false);

Widget darkThemeSetting() => _themeSetting(darkSlot: true);

Widget _themeSetting({required bool darkSlot}) {
  return StatefulBuilder(
    builder: (context, setState) {
      final code = darkSlot ? _themeDark : _themeLight;
      return ListTile(
        title: Text(darkSlot ? '深色模式主题' : '主题'),
        subtitle: Text(themeDisplayName(code)),
        onTap: () async {
          final choice = await chooseMapDialog<String>(
            context,
            title: darkSlot ? '选择深色模式主题' : '选择主题',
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
          if (context.mounted) setState(() {});
          themeEvent.broadcast();
        },
      );
    },
  );
}

const Key settingsAccentColorKey = Key('SETTINGS_ACCENT_COLOR_ENTRY');
const Key settingsSimpleModeKey = Key('SETTINGS_SIMPLE_MODE_SWITCH');
const Key settingsReduceAnimationsKey = Key(
  'SETTINGS_REDUCE_ANIMATIONS_SWITCH',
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
      themeEvent.broadcast();
    } catch (_) {
      if (mounted) defaultToast(context, '保存外观设置失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      key: widget.tileKey,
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
      themeEvent.broadcast();
    } catch (_) {
      if (mounted) defaultToast(context, '保存外观设置失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = appearance.accentColor;
    return ListTile(
      key: settingsAccentColorKey,
      title: const Text('自定义强调色'),
      subtitle: Text(accent == null ? '使用默认强调色' : accentHex(accent)),
      leading: Icon(Icons.color_lens_outlined, color: accent),
      onTap: _busy ? null : () => _change(reset: false),
      trailing: accent == null
          ? null
          : IconButton(
              tooltip: '恢复默认强调色',
              onPressed: _busy ? null : () => _change(reset: true),
              icon: const Icon(Icons.restart_alt),
            ),
    );
  }
}
