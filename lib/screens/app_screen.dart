import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/themes.dart'
    show appAccentColor, simpleModeEnabled;
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/components/feed_prefetch_controller.dart';
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/rank_screen.dart';

const Key mainBottomNavKey = Key('MAIN_BOTTOM_NAV');

class AppScreen extends StatefulWidget {
  final int initialIndex;

  const AppScreen({this.initialIndex = 0, super.key});

  @override
  State<StatefulWidget> createState() => _AppScreenState();
}

class _AppScreenState extends State<AppScreen> {
  static const int _homeTabIndex = 0;
  static const int _updatesTabIndex = 1;
  static const int _rankTabIndex = 2;
  static const int _bookshelfTabIndex = 3;
  static const int _tabCount = 4;

  late int _currentIndex;
  late final List<Widget?> _pages = List<Widget?>.filled(_tabCount, null);

  @override
  void initState() {
    super.initState();
    unawaited(feedNetwork.ensureInitialized());
    _currentIndex = widget.initialIndex.clamp(0, _tabCount - 1);
    _pages[_currentIndex] = _createTab(_currentIndex);
  }

  Widget _createTab(int index) {
    switch (index) {
      case _homeTabIndex:
        return HomeScreen(onOpenUpdates: () => _selectTab(_updatesTabIndex));
      case _updatesTabIndex:
        return BrowserScreen(
          inMainTab: true,
          onOpenUpdates: () => _selectTab(_updatesTabIndex),
        );
      case _rankTabIndex:
        return const RankScreen(inMainTab: true);
      case _bookshelfTabIndex:
        return const FavouriteScreen(inMainTab: true);
      default:
        return HomeScreen(onOpenUpdates: () => _selectTab(_updatesTabIndex));
    }
  }

  void _selectTab(int index) {
    if (index < 0 || index >= _tabCount || index == _currentIndex) {
      return;
    }
    setState(() {
      _pages[index] ??= _createTab(index);
      _currentIndex = index;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = appAccentColor(context);
    return Scaffold(
      body: IndexedStack(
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
      ),
      bottomNavigationBar: MediaQuery.withClampedTextScaling(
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
