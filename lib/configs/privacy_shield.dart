import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';
import 'appearance.dart';

const String privacyShieldBackgroundBlurProperty = 'privacy.background_blur';
const String privacyShieldBlockScreenshotsProperty =
    'privacy.block_screenshots';

const Key settingsPrivacyBackgroundBlurKey = Key(
  'SETTINGS_PRIVACY_BACKGROUND_BLUR_SWITCH',
);
const Key settingsPrivacyBlockScreenshotsKey = Key(
  'SETTINGS_PRIVACY_BLOCK_SCREENSHOTS_SWITCH',
);
const Key settingsPrivacyPreviewCardKey = Key('SETTINGS_PRIVACY_PREVIEW_CARD');
const Key privacyShieldOverlayKey = Key('PRIVACY_SHIELD_OVERLAY');

@immutable
class PrivacyShieldSettings {
  final bool backgroundBlurEnabled;
  final bool blockScreenshotsEnabled;

  const PrivacyShieldSettings({
    this.backgroundBlurEnabled = false,
    this.blockScreenshotsEnabled = false,
  });

  PrivacyShieldSettings copyWith({
    bool? backgroundBlurEnabled,
    bool? blockScreenshotsEnabled,
  }) => PrivacyShieldSettings(
    backgroundBlurEnabled: backgroundBlurEnabled ?? this.backgroundBlurEnabled,
    blockScreenshotsEnabled:
        blockScreenshotsEnabled ?? this.blockScreenshotsEnabled,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PrivacyShieldSettings &&
          other.backgroundBlurEnabled == backgroundBlurEnabled &&
          other.blockScreenshotsEnabled == blockScreenshotsEnabled;

  @override
  int get hashCode =>
      Object.hash(backgroundBlurEnabled, blockScreenshotsEnabled);
}

final ValueNotifier<PrivacyShieldSettings> privacyShieldState =
    ValueNotifier<PrivacyShieldSettings>(const PrivacyShieldSettings());

bool get privacyBackgroundBlurEnabled =>
    privacyShieldState.value.backgroundBlurEnabled;

bool get privacyBlockScreenshotsEnabled =>
    privacyShieldState.value.blockScreenshotsEnabled;

Future<void> _syncAndroidWindowPrivacy(PrivacyShieldSettings settings) async {
  await methods.androidSetWindowPrivacy(
    hideRecents: settings.backgroundBlurEnabled,
    blockScreenshots: settings.blockScreenshotsEnabled,
  );
}

Future<void> initPrivacyShield() async {
  final values = await Future.wait<String>(<Future<String>>[
    methods.loadProperty(k: privacyShieldBackgroundBlurProperty),
    methods.loadProperty(k: privacyShieldBlockScreenshotsProperty),
  ]);
  final next = PrivacyShieldSettings(
    backgroundBlurEnabled: values[0].trim() == 'true',
    blockScreenshotsEnabled: values[1].trim() == 'true',
  );
  privacyShieldState.value = next;
  await _syncAndroidWindowPrivacy(next);
}

Future<void> setPrivacyBackgroundBlur(bool enabled) async {
  await methods.saveProperty(
    k: privacyShieldBackgroundBlurProperty,
    v: enabled.toString(),
  );
  final next = privacyShieldState.value.copyWith(
    backgroundBlurEnabled: enabled,
  );
  privacyShieldState.value = next;
  await _syncAndroidWindowPrivacy(next);
}

Future<void> setPrivacyBlockScreenshots(bool enabled) async {
  await methods.saveProperty(
    k: privacyShieldBlockScreenshotsProperty,
    v: enabled.toString(),
  );
  final next = privacyShieldState.value.copyWith(
    blockScreenshotsEnabled: enabled,
  );
  privacyShieldState.value = next;
  await _syncAndroidWindowPrivacy(next);
}

@visibleForTesting
void resetPrivacyShieldForTest() {
  privacyShieldState.value = const PrivacyShieldSettings();
}

Widget privacyBackgroundBlurSetting() => const _PrivacyShieldSwitchTile(
  tileKey: settingsPrivacyBackgroundBlurKey,
  title: '后台模糊与隐私遮罩',
  subtitle: '切换应用时自动覆盖磨砂遮罩，隐藏多任务缩略图中的漫画内容',
  isScreenshotBlock: false,
);

Widget privacyBlockScreenshotsSetting() => const _PrivacyShieldSwitchTile(
  tileKey: settingsPrivacyBlockScreenshotsKey,
  title: '禁止截屏与录屏',
  subtitle: '在 Android 上启用安全窗口，禁止系统截屏与录屏',
  isScreenshotBlock: true,
);

class _PrivacyShieldSwitchTile extends StatefulWidget {
  final Key tileKey;
  final String title;
  final String subtitle;
  final bool isScreenshotBlock;

  const _PrivacyShieldSwitchTile({
    required this.tileKey,
    required this.title,
    required this.subtitle,
    required this.isScreenshotBlock,
  });

  @override
  State<_PrivacyShieldSwitchTile> createState() =>
      _PrivacyShieldSwitchTileState();
}

class _PrivacyShieldSwitchTileState extends State<_PrivacyShieldSwitchTile> {
  bool _saving = false;

  Future<void> _toggle(bool value) async {
    setState(() => _saving = true);
    try {
      if (widget.isScreenshotBlock) {
        await setPrivacyBlockScreenshots(value);
      } else {
        await setPrivacyBackgroundBlur(value);
      }
    } catch (_) {
      if (mounted) defaultToast(context, '保存隐私保护设置失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PrivacyShieldSettings>(
      valueListenable: privacyShieldState,
      builder: (BuildContext context, PrivacyShieldSettings settings, _) {
        final current = widget.isScreenshotBlock
            ? settings.blockScreenshotsEnabled
            : settings.backgroundBlurEnabled;
        return SwitchListTile.adaptive(
          key: widget.tileKey,
          dense: true,
          title: Text(widget.title),
          subtitle: Text(widget.subtitle),
          value: current,
          onChanged: _saving ? null : _toggle,
        );
      },
    );
  }
}

/// Compact side-by-side preview card inside Appearance settings illustrating
/// the frosted Recents privacy curtain without exposing any comic titles or art.
class PrivacyShieldPreviewCard extends StatelessWidget {
  const PrivacyShieldPreviewCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final pureBlack = dark && appearance.pureBlackDarkMode;
    final cardBackground = pureBlack
        ? const Color(0xFF0A0A0A)
        : dark
        ? colorScheme.surface.withValues(alpha: 0.9)
        : colorScheme.onSurface.withValues(alpha: 0.025);
    final borderColor = theme.dividerColor;
    final frameBackground = pureBlack
        ? Colors.black
        : theme.scaffoldBackgroundColor;

    return ValueListenableBuilder<PrivacyShieldSettings>(
      valueListenable: privacyShieldState,
      builder: (BuildContext context, PrivacyShieldSettings settings, _) {
        final protected =
            settings.backgroundBlurEnabled || settings.blockScreenshotsEnabled;
        final caption = protected
            ? '多任务切换器已遮罩，返回即恢复阅读'
            : '开启后切换应用将自动覆盖磨砂遮罩，保护阅读隐私';
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Container(
            key: settingsPrivacyPreviewCardKey,
            decoration: BoxDecoration(
              color: cardBackground,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: borderColor),
            ),
            padding: const EdgeInsets.all(12),
            child: Row(
              children: <Widget>[
                Container(
                  width: 56,
                  height: 96,
                  decoration: BoxDecoration(
                    color: frameBackground,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: borderColor),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.all(6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Container(
                              height: 24,
                              decoration: BoxDecoration(
                                color: colorScheme.onSurface.withValues(
                                  alpha: 0.14,
                                ),
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                            const SizedBox(height: 5),
                            Expanded(
                              child: Row(
                                children: <Widget>[
                                  Expanded(
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: colorScheme.onSurface.withValues(
                                          alpha: 0.10,
                                        ),
                                        borderRadius: BorderRadius.circular(3),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: colorScheme.onSurface.withValues(
                                          alpha: 0.16,
                                        ),
                                        borderRadius: BorderRadius.circular(3),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 5),
                            FractionallySizedBox(
                              widthFactor: 0.72,
                              child: Container(
                                height: 6,
                                decoration: BoxDecoration(
                                  color: colorScheme.onSurface.withValues(
                                    alpha: 0.12,
                                  ),
                                  borderRadius: BorderRadius.circular(3),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (protected)
                        BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 3.5, sigmaY: 3.5),
                          child: ColoredBox(
                            color: frameBackground.withValues(
                              alpha: pureBlack ? 0.85 : 0.72,
                            ),
                            child: Center(
                              child: Icon(
                                Icons.shield_outlined,
                                size: 20,
                                color: colorScheme.onSurface,
                              ),
                            ),
                          ),
                        )
                      else
                        Center(
                          child: Icon(
                            Icons.shield_outlined,
                            size: 18,
                            color: colorScheme.onSurfaceVariant.withValues(
                              alpha: 0.45,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '后台预览效果',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        caption,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Full-screen neutral frosted curtain rendered above the active route when the
/// app enters `inactive`, `hidden`, or `paused` states and the privacy shield
/// preference is enabled. Never displays comic titles or cover art.
class PrivacyShieldOverlay extends StatelessWidget {
  final bool visible;
  final bool reduceMotion;

  const PrivacyShieldOverlay({
    super.key,
    required this.visible,
    required this.reduceMotion,
  });

  @override
  Widget build(BuildContext context) {
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 140);
    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedSwitcher(
          duration: duration,
          reverseDuration: duration,
          child: visible
              ? const _PrivacyShieldCurtain(key: privacyShieldOverlayKey)
              : const SizedBox.shrink(),
        ),
      ),
    );
  }
}

class _PrivacyShieldCurtain extends StatelessWidget {
  const _PrivacyShieldCurtain({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final pureBlack = dark && appearance.pureBlackDarkMode;
    final scrimColor = pureBlack
        ? Colors.black.withValues(alpha: 0.94)
        : dark
        ? theme.scaffoldBackgroundColor.withValues(alpha: 0.90)
        : theme.scaffoldBackgroundColor.withValues(alpha: 0.90);
    final iconColor = theme.colorScheme.onSurface.withValues(alpha: 0.72);

    return SizedBox.expand(
      child: AbsorbPointer(
        child: ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: ColoredBox(
              color: scrimColor,
              child: Center(
                child: Icon(Icons.shield_outlined, size: 48, color: iconColor),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
