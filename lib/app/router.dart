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

final routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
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
      GoRoute(
        path: '/detail',
        builder: (context, state) {
          final item = state.extra as MediaItem;
          return MediaDetailScreen(item: item);
        },
      ),
      GoRoute(
        path: '/player',
        builder: (context, state) {
          final item = state.extra as MediaItem;
          return PlayerScreen(item: item);
        },
      ),
      GoRoute(
        path: '/cast-remote',
        builder: (context, state) => const CastRemoteScreen(),
      ),
    ],
  );
});

class _AppShell extends StatelessWidget {
  const _AppShell({required this.location, required this.child});

  final String location;
  final Widget child;

  int get _selectedIndex {
    if (location.startsWith('/files')) return 1;
    if (location.startsWith('/settings')) return 2;
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          Expanded(child: child),
          const MiniCastBar(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: (index) {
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
        },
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
    );
  }
}
