import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:wnacg/basic/commons.dart' show defaultToast;
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/themes.dart'
    show appAccentColor, simpleModeEnabled;
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/components/feed_prefetch_controller.dart';
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/rank_screen.dart';

const Key mainBottomNavKey = Key('MAIN_BOTTOM_NAV');
const Key mainNavRailKey = Key('MAIN_NAV_RAIL');

const double _kCompactRailBreakpoint = 600.0;
const double _kExtendedRailBreakpoint = 1024.0;
const Duration _kDoubleBackExitWindow = Duration(seconds: 2);

class AppScreen extends StatefulWidget {
  final int initialIndex;
  @visibleForTesting
  final DateTime Function()? nowProvider;
  @visibleForTesting
  final VoidCallback? onExitApp;

  const AppScreen({
    this.initialIndex = 0,
    this.nowProvider,
    this.onExitApp,
    super.key,
  });

  @override
  State<StatefulWidget> createState() => _AppScreenState();
}

class _AppScreenState extends State<AppScreen> {
  static const int _homeTabIndex = 0;
  static const int _updatesTabIndex = 1;
  static const int _rankTabIndex = 2;
  static const int _bookshelfTabIndex = 3;
  static const int _tabCount = 4;

  static const Key _contentSlotKey = ValueKey<String>('app_screen_content');

  late int _currentIndex;
  late final List<Widget?> _pages = List<Widget?>.filled(_tabCount, null);
  late final List<ValueNotifier<int>> _tabReselectSignals =
      List<ValueNotifier<int>>.generate(
        _tabCount,
        (_) => ValueNotifier<int>(0),
        growable: false,
      );
  DateTime? _lastBackPressAt;

  @override
  void initState() {
    super.initState();
    unawaited(feedNetwork.ensureInitialized());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(checkAndPromptStartupUpdate(context));
    });
    _currentIndex = widget.initialIndex.clamp(0, _tabCount - 1);
    _pages[_currentIndex] = _createTab(_currentIndex);
  }

  @override
  void dispose() {
    for (final signal in _tabReselectSignals) {
      signal.dispose();
    }
    super.dispose();
  }

  Widget _createTab(int index) {
    final reselect = _tabReselectSignals[index];
    switch (index) {
      case _homeTabIndex:
        return HomeScreen(
          onOpenUpdates: () => _selectTab(_updatesTabIndex),
          reselectListenable: reselect,
        );
      case _updatesTabIndex:
        return BrowserScreen(
          inMainTab: true,
          onOpenUpdates: () => _selectTab(_updatesTabIndex),
          reselectListenable: reselect,
        );
      case _rankTabIndex:
        return RankScreen(inMainTab: true, reselectListenable: reselect);
      case _bookshelfTabIndex:
        return FavouriteScreen(inMainTab: true, reselectListenable: reselect);
      default:
        return HomeScreen(
          onOpenUpdates: () => _selectTab(_updatesTabIndex),
          reselectListenable: reselect,
        );
    }
  }

  void _selectTab(int index) {
    if (index < 0 || index >= _tabCount) {
      return;
    }
    if (index == _currentIndex) {
      _tabReselectSignals[index].value++;
      return;
    }
    _lastBackPressAt = null;
    setState(() {
      _pages[index] ??= _createTab(index);
      _currentIndex = index;
    });
  }

  void _handlePopInvoked(bool didPop, Object? _) {
    if (didPop) {
      return;
    }
    if (_currentIndex != _homeTabIndex) {
      _selectTab(_homeTabIndex);
      return;
    }
    final now = widget.nowProvider?.call() ?? DateTime.now();
    final last = _lastBackPressAt;
    if (last != null && now.difference(last) <= _kDoubleBackExitWindow) {
      _lastBackPressAt = null;
      if (widget.onExitApp != null) {
        widget.onExitApp!.call();
      } else {
        unawaited(SystemNavigator.pop());
      }
      return;
    }
    _lastBackPressAt = now;
    defaultToast(context, '再按一次退出应用');
  }

  Widget _buildRailLeading(BuildContext context, {required bool extended}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = appAccentColor(context);
    final emblem = Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: selected.withValues(alpha: 0.12),
        shape: BoxShape.circle,
        border: Border.all(color: scheme.outlineVariant),
      ),
      alignment: Alignment.center,
      child: Icon(Icons.menu_book_rounded, size: 20, color: selected),
    );
    if (!extended) {
      return Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 8),
        child: emblem,
      );
    }
    return SizedBox(
      width: 200,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Row(
          children: [
            emblem,
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '漫画目录',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '阅读器',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNavigationRail(BuildContext context, {required bool extended}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = appAccentColor(context);
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: NavigationRail(
        key: mainNavRailKey,
        extended: extended,
        minWidth: 76,
        minExtendedWidth: 200,
        backgroundColor: theme.scaffoldBackgroundColor,
        selectedIndex: _currentIndex,
        onDestinationSelected: _selectTab,
        labelType: extended
            ? NavigationRailLabelType.none
            : NavigationRailLabelType.all,
        useIndicator: !simpleModeEnabled,
        indicatorColor: selected.withValues(alpha: 0.12),
        selectedIconTheme: IconThemeData(color: selected),
        unselectedIconTheme: IconThemeData(color: scheme.onSurfaceVariant),
        selectedLabelTextStyle: theme.textTheme.labelMedium?.copyWith(
          color: selected,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelTextStyle: theme.textTheme.labelMedium?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
        leading: _buildRailLeading(context, extended: extended),
        destinations: const [
          NavigationRailDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home_rounded),
            label: Text('首页'),
          ),
          NavigationRailDestination(
            icon: Icon(Icons.update_outlined),
            selectedIcon: Icon(Icons.update),
            label: Text('更新'),
          ),
          NavigationRailDestination(
            icon: Icon(Icons.bar_chart_outlined),
            selectedIcon: Icon(Icons.bar_chart_rounded),
            label: Text('排行'),
          ),
          NavigationRailDestination(
            icon: Icon(Icons.bookmarks_outlined),
            selectedIcon: Icon(Icons.bookmarks_rounded),
            label: Text('我的书架'),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomNavigationBar(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = appAccentColor(context);
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: theme.dividerColor)),
        ),
        child: BottomNavigationBar(
          key: mainBottomNavKey,
          type: BottomNavigationBarType.fixed,
          elevation: 0,
          currentIndex: _currentIndex,
          onTap: _selectTab,
          backgroundColor: theme.scaffoldBackgroundColor,
          selectedItemColor: selected,
          unselectedItemColor: scheme.onSurfaceVariant,
          selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600),
          selectedFontSize: 12,
          unselectedFontSize: 12,
          items: const [
            BottomNavigationBarItem(
              icon: Icon(Icons.home_outlined),
              activeIcon: _SelectedTabIcon(Icons.home_rounded),
              label: '首页',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.update_outlined),
              activeIcon: _SelectedTabIcon(Icons.update),
              label: '更新',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.bar_chart_outlined),
              activeIcon: _SelectedTabIcon(Icons.bar_chart_rounded),
              label: '排行',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.bookmarks_outlined),
              activeIcon: _SelectedTabIcon(Icons.bookmarks_rounded),
              label: '我的书架',
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final content = IndexedStack(
      index: _currentIndex,
      children: [
        for (var i = 0; i < _tabCount; i++)
          TickerMode(
            enabled: _currentIndex == i,
            child: FeedVisibilityScope(
              isActive: _currentIndex == i,
              child: _pages[i] ?? const SizedBox.shrink(),
            ),
          ),
      ],
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _handlePopInvoked,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final width =
              constraints.maxWidth.isFinite && constraints.maxWidth > 0
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width;
          final useRail = width >= _kCompactRailBreakpoint;
          final extendedRail = width >= _kExtendedRailBreakpoint;
          return Scaffold(
            body: Row(
              children: [
                if (useRail) ...[
                  _buildNavigationRail(context, extended: extendedRail),
                  VerticalDivider(
                    width: 1,
                    thickness: 1,
                    color: theme.dividerColor,
                  ),
                ],
                Expanded(key: _contentSlotKey, child: content),
              ],
            ),
            bottomNavigationBar: useRail
                ? null
                : _buildBottomNavigationBar(context),
          );
        },
      ),
    );
  }
}

class _SelectedTabIcon extends StatelessWidget {
  final IconData icon;

  const _SelectedTabIcon(this.icon);

  @override
  Widget build(BuildContext context) {
    if (simpleModeEnabled) return Icon(icon);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: appAccentColor(context).withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(14),
      ),
      child: SizedBox(width: 48, height: 28, child: Icon(icon)),
    );
  }
}
