import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/configs/app_update_state.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart'
    show labTagRecommendController;
import 'package:wnacg/screens/settings_screen.dart';

const Key mainTabDiscoveryActionKey = Key('MAIN_TAB_DISCOVERY_ACTION');
const Key mainTabSearchActionKey = Key('MAIN_TAB_SEARCH_ACTION');
const Key mainTabSettingsActionKey = Key('MAIN_TAB_SETTINGS_ACTION');
const Key mainTabSettingsUpdateBadgeKey = Key('MAIN_TAB_SETTINGS_UPDATE_BADGE');
const Key mainTabOverflowActionKey = Key('MAIN_TAB_OVERFLOW_ACTION');

/// A display-only menu description. Screen owners supply their existing actions.
class MainTabOverflowEntry {
  final String? value;
  final IconData? icon;
  final String? label;
  final String? trailingText;
  final VoidCallback? onSelected;

  const MainTabOverflowEntry.item({
    required String this.value,
    required IconData this.icon,
    required String this.label,
    this.trailingText,
    required VoidCallback this.onSelected,
  });

  const MainTabOverflowEntry.divider()
    : value = null,
      icon = null,
      label = null,
      trailingText = null,
      onSelected = null;
}

void openSettingsScreen(BuildContext context) {
  Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
}

void openRecommendDiscoveryScreen(
  BuildContext context, {
  List<String> initialSeedTags = const <String>[],
}) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => RecommendDiscoveryScreen(
        controller: labTagRecommendController,
        initialSeedTags: initialSeedTags,
      ),
    ),
  );
}

TextStyle mainTabTitleTextStyle(BuildContext context) {
  final theme = Theme.of(context);
  final narrow = MediaQuery.sizeOf(context).width < 360;
  return (theme.textTheme.titleLarge ?? const TextStyle()).copyWith(
    fontSize: narrow ? 18 : 20,
    fontWeight: FontWeight.w700,
    height: 1.2,
    color: theme.colorScheme.onSurface,
  );
}

AppBar buildMainTabAppBar({
  required BuildContext context,
  required Widget title,
  bool compactTitleSpacing = false,
  bool automaticallyImplyLeading = true,
  bool showBottomBorder = true,
  VoidCallback? onDiscovery,
  Key discoveryKey = mainTabDiscoveryActionKey,
  VoidCallback? onSearch,
  Key searchKey = mainTabSearchActionKey,
  List<Widget> extraPrimaryActions = const <Widget>[],
  bool showSettings = true,
  Key settingsKey = mainTabSettingsActionKey,
  List<MainTabOverflowEntry> Function(BuildContext)? overflowBuilder,
  Key overflowKey = mainTabOverflowActionKey,
}) {
  final theme = Theme.of(context);
  final titleStyle = mainTabTitleTextStyle(context);
  final scaledTitle = MediaQuery.textScalerOf(
    context,
  ).scale(titleStyle.fontSize!);
  final toolbarHeight = (scaledTitle * 1.2 + 16)
      .clamp(kToolbarHeight, 92.0)
      .toDouble();
  final overflowEntries =
      overflowBuilder?.call(context) ?? const <MainTabOverflowEntry>[];

  return AppBar(
    centerTitle: false,
    elevation: 0,
    scrolledUnderElevation: 0,
    surfaceTintColor: Colors.transparent,
    backgroundColor: theme.scaffoldBackgroundColor,
    foregroundColor: theme.colorScheme.onSurface,
    iconTheme: IconThemeData(color: theme.colorScheme.onSurface),
    actionsIconTheme: IconThemeData(color: theme.colorScheme.onSurface),
    systemOverlayStyle: theme.brightness == Brightness.dark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark,
    shape: showBottomBorder
        ? Border(bottom: BorderSide(color: theme.dividerColor))
        : const Border(),
    toolbarHeight: toolbarHeight,
    automaticallyImplyLeading: automaticallyImplyLeading,
    titleSpacing: compactTitleSpacing ? 10 : 16,
    titleTextStyle: titleStyle,
    title: title,
    actions: [
      ...extraPrimaryActions,
      if (onDiscovery != null)
        IconButton(
          key: discoveryKey,
          tooltip: '个性发现',
          onPressed: onDiscovery,
          icon: const Icon(Icons.explore_outlined),
        ),
      if (onSearch != null)
        IconButton(
          key: searchKey,
          tooltip: '搜索',
          onPressed: onSearch,
          icon: const Icon(Icons.search),
        ),
      if (showSettings)
        ValueListenableBuilder<AppUpdateState>(
          valueListenable: appUpdateState,
          builder: (BuildContext buttonContext, AppUpdateState updateState, _) {
            final hasUpdate = updateState.hasUnignoredUpdate;
            return IconButton(
              key: settingsKey,
              tooltip: hasUpdate ? '设置（有新版本可用）' : '设置',
              onPressed: () => openSettingsScreen(buttonContext),
              icon: hasUpdate
                  ? Stack(
                      clipBehavior: Clip.none,
                      children: <Widget>[
                        const Icon(Icons.settings),
                        Positioned(
                          right: -2,
                          top: -2,
                          child: Container(
                            key: mainTabSettingsUpdateBadgeKey,
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: Theme.of(buttonContext).colorScheme.error,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ],
                    )
                  : const Icon(Icons.settings),
            );
          },
        ),
      if (overflowEntries.isNotEmpty)
        PopupMenuButton<MainTabOverflowEntry>(
          key: overflowKey,
          tooltip: '更多选项',
          onSelected: (entry) => entry.onSelected?.call(),
          itemBuilder: (menuContext) => [
            for (final entry in overflowBuilder!(menuContext))
              if (entry.value == null)
                const PopupMenuDivider()
              else
                PopupMenuItem<MainTabOverflowEntry>(
                  value: entry,
                  child: Row(
                    children: [
                      Icon(entry.icon, size: 20),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(entry.label!),
                              if (entry.trailingText != null)
                                Text(
                                  entry.trailingText!,
                                  style: Theme.of(
                                    menuContext,
                                  ).textTheme.bodySmall,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
          ],
        ),
    ],
  );
}
