import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../providers/library_provider.dart';
import '../../services/proxy/local_media_proxy_server.dart';
import '../../services/storage/database_service.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _tmdbController = TextEditingController();
  String _lanIp = '...';

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final key = await ref.read(databaseServiceProvider).getTmdbApiKey();
    final ip = await ref.read(localProxyProvider).getLocalLanIp();
    if (mounted) {
      _tmdbController.text = key;
      setState(() => _lanIp = ip);
    }
  }

  @override
  void dispose() {
    _tmdbController.dispose();
    super.dispose();
  }

  Future<void> _showAddWebDavDialog() async {
    final nameCtrl = TextEditingController(text: '我的 NAS / Alist');
    final urlCtrl = TextEditingController(text: 'http://192.168.1.10:5244/dav');
    final rootCtrl = TextEditingController(text: '/');
    final userCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    var allowInsecure = false;
    var saving = false;
    String? errorMsg;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: const Text('添加 WebDAV 数据源'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: '名称'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: urlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'WebDAV 服务器地址',
                    hintText: 'https://nas.example.com:5006',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: rootCtrl,
                  decoration: const InputDecoration(
                    labelText: '媒体根目录',
                    hintText: '/Movies',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: userCtrl,
                  decoration: const InputDecoration(labelText: '用户名'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: passCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '密码'),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('允许自签 HTTPS 证书'),
                  value: allowInsecure,
                  onChanged: (v) => setDialogState(() => allowInsecure = v),
                ),
                if (errorMsg != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      errorMsg!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.redAccent,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      setDialogState(() {
                        saving = true;
                        errorMsg = null;
                      });
                      try {
                        final src = await ref
                            .read(sourcesProvider.notifier)
                            .addOrUpdateSource(
                              name: nameCtrl.text,
                              baseUrl: urlCtrl.text,
                              username: userCtrl.text,
                              password: passCtrl.text,
                              rootPath: rootCtrl.text,
                              allowInsecureTls: allowInsecure,
                            );
                        if (ctx.mounted) Navigator.pop(ctx);
                        await ref.read(sourcesProvider.notifier).syncSource(src);
                      } catch (e) {
                        setDialogState(() {
                          saving = false;
                          errorMsg = '连接失败: $e';
                        });
                      }
                    },
              child: Text(saving ? '测试连接中...' : '保存并扫描'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sourcesAsync = ref.watch(sourcesProvider);
    final proxy = ref.watch(localProxyProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('设置与媒体源')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'WebDAV 媒体源',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
                ),
              ),
              TextButton.icon(
                onPressed: _showAddWebDavDialog,
                icon: const Icon(Icons.add),
                label: const Text('新增'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          sourcesAsync.when(
            loading: () => const LinearProgressIndicator(),
            error: (err, _) => Text('读取源失败: $err'),
            data: (sources) {
              if (sources.isEmpty) {
                return Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppTheme.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.border),
                  ),
                  child: const Text(
                    '暂无 WebDAV 源，点击右上角“新增”以连接 NAS / Alist。',
                    style: TextStyle(color: AppTheme.textSecondary),
                  ),
                );
              }
              return Column(
                children: sources.map((s) {
                  return Card(
                    color: AppTheme.surface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: const BorderSide(color: AppTheme.border),
                    ),
                    child: ListTile(
                      title: Text(s.name),
                      subtitle: Text('${s.baseUrl}${s.normalizedRootPath}'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.sync_rounded),
                            tooltip: '扫描刮削',
                            onPressed: () =>
                                ref.read(sourcesProvider.notifier).syncSource(s),
                          ),
                          IconButton(
                            icon: const Icon(
                              Icons.delete_outline,
                              color: Colors.redAccent,
                            ),
                            onPressed: () => ref
                                .read(sourcesProvider.notifier)
                                .deleteSource(s.id),
                          ),
                        ],
                      ),
                    ),
                  );
                }).toList(),
              );
            },
          ),
          const SizedBox(height: 24),
          const Text(
            'TMDB 海报刮削',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _tmdbController,
            decoration: const InputDecoration(
              labelText: 'TMDB API Key (v3 auth)',
              hintText: '填写后扫描 WebDAV 将自动匹配中文海报与简介',
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: () async {
                await ref
                    .read(databaseServiceProvider)
                    .saveTmdbApiKey(_tmdbController.text);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('TMDB API Key 已安全保存')),
                  );
                }
              },
              child: const Text('保存 API Key'),
            ),
          ),
          const SizedBox(height: 24),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '本地投屏代理状态',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '监听状态: ${proxy.isRunning ? "运行中" : "未启动"}',
                  style: const TextStyle(color: AppTheme.textSecondary),
                ),
                Text(
                  '局域网地址: http://$_lanIp:${proxy.port}',
                  style: const TextStyle(color: AppTheme.accentSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
