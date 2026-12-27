import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../models/media_item.dart';
import '../ui/screens/cast_remote_screen.dart';
import '../ui/screens/files_screen.dart';
import '../ui/screens/home_screen.dart';
import '../ui/screens/media_detail_screen.dart';
import '../ui/screens/player_screen.dart';
import '../ui/screens/settings_screen.dart';
import '../ui/widgets/mini_cast_bar.dart';

/// Global keys let the app-level back handling reach the right navigator
/// without a BuildContext.
final rootNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'root');

final routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: '/library',
    routes: [
      ShellRoute(
        builder: (context, state, child) {
          return _AppShell(location: state.uri.toString(), child: child);
        },
        routes: [
          GoRoute(
            path: '/library',
            builder: (context, state) => const HomeScreen(),
          ),
          GoRoute(
            path: '/files',
            builder: (context, state) => const FilesScreen(),
          ),
          GoRoute(
            path: '/settings',
            builder: (context, state) => const SettingsScreen(),
          ),
        ],
      ),
      // Every page pushed above the shell gets a PopScope that closes it
      // through go_router. That keeps the AppBar back button and the Android
      // back gesture on the same, correct exit path instead of a raw
      // Navigator.pop on the root navigator.
      GoRoute(
        path: '/detail',
        pageBuilder: (context, state) {
          final item = state.extra as MediaItem;
          return MaterialPage<void>(
            key: state.pageKey,
            child: _ClosablePage(child: MediaDetailScreen(item: item)),
          );
        },
      ),
      GoRoute(
        path: '/player',
        pageBuilder: (context, state) {
          final item = state.extra as MediaItem;
          return MaterialPage<void>(
            key: state.pageKey,
            child: PlayerScreen(item: item),
          );
        },
      ),
      GoRoute(
        path: '/cast-remote',
        pageBuilder: (context, state) => MaterialPage<void>(
          key: state.pageKey,
          child: const _ClosablePage(child: CastRemoteScreen()),
        ),
      ),
    ],
  );
});

/// Pops the enclosing route through go_router on system back.
///
/// Only used for pages that have no back handling of their own (detail,
/// cast remote); the player manages its own shutdown in [PlayerScreen].
class _ClosablePage extends ConsumerStatefulWidget {
  const _ClosablePage({required this.child});

  final Widget child;

  @override
  ConsumerState<_ClosablePage> createState() => _ClosablePageState();
}

class _ClosablePageState extends ConsumerState<_ClosablePage> {
  bool _leaving = false;

  Future<void> _close() async {
    if (_leaving) return;
    _leaving = true;
    try {
      if (!mounted) return;
      final router = GoRouter.maybeOf(context);
      if (router != null && router.canPop()) {
        router.pop();
      }
    } finally {
      _leaving = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _close();
      },
      child: widget.child,
    );
  }
}

class _AppShell extends ConsumerStatefulWidget {
  const _AppShell({required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  ConsumerState<_AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<_AppShell> {
  int get _selectedIndex {
    if (widget.location.startsWith('/files')) return 1;
    if (widget.location.startsWith('/settings')) return 2;
    return 0;
  }

  bool get _onTopTab => _selectedIndex == 0;

  void _goTab(int index) {
    switch (index) {
      case 0:
        context.go('/library');
        break;
      case 1:
        context.go('/files');
        break;
      case 2:
        context.go('/settings');
        break;
    }
  }

  /// System back on a tab root: return to the library first, then let the
  /// framework exit the app from there. Previously the root route had nothing
  /// to pop, so the very first back gesture anywhere in the shell quit the
  /// app even when the user was on the Settings or Files tab.
  void _handleRootBack() {
    if (!_onTopTab) {
      _goTab(0);
      return;
    }
    // At the library root: hand the event to the framework. `maybePop` on a
    // route with no pop handler lets Android finish the activity normally.
    final navigator = rootNavigatorKey.currentState;
    navigator?.maybePop();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        // This handler only runs when the shell itself is the top route:
        // any detail/player/remote page pushed above it has its own PopScope
        // and consumes the back gesture first.
        _handleRootBack();
      },
      child: Scaffold(
        body: Column(
          children: [
            Expanded(child: widget.child),
            const MiniCastBar(),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _selectedIndex,
          onDestinationSelected: _goTab,
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.movie_outlined),
              selectedIcon: Icon(Icons.movie),
              label: '媒体库',
            ),
            NavigationDestination(
              icon: Icon(Icons.folder_outlined),
              selectedIcon: Icon(Icons.folder),
              label: '文件源',
            ),
            NavigationDestination(
              icon: Icon(Icons.tune_outlined),
              selectedIcon: Icon(Icons.tune),
              label: '设置',
            ),
          ],
        ),
      ),
    );
  }
}
