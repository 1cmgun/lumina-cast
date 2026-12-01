import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';

import 'app/router.dart';
import 'app/theme.dart';
import 'services/proxy/local_media_proxy_server.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  final container = ProviderContainer();
  await container.read(localProxyProvider).start();

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const LuminaCastApp(),
    ),
  );
}

class LuminaCastApp extends ConsumerWidget {
  const LuminaCastApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    return MaterialApp.router(
      title: 'LuminaCast',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      routerConfig: router,
    );
  }
}
