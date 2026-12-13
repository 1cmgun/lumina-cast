import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../providers/library_provider.dart';
import '../../services/proxy/local_media_proxy_server.dart';
import '../../services/scraper/tmdb_service.dart';
import '../../services/storage/database_service.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _tmdbController = TextEditingController();
  final _tmdbBaseUrlController = TextEditingController();
  String _lanIp = '...';
  bool _validating = false;
  ScrapeSourceMode _mode = ScrapeSourceMode.auto;
  bool _bangumiChecking = false;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final db = ref.read(databaseServiceProvider);
    final key = await db.getTmdbApiKey();
    final baseUrl = await db.getTmdbBaseUrl();
    final mode = await db.getScrapeSourceMode();
    final ip = await ref.read(localProxyProvider).getLocalLanIp();
    if (mounted) {
      _tmdbController.text = key;
      _tmdbBaseUrlController.text = baseUrl;
      setState(() {
        _lanIp = ip;
        _mode = mode;
      });
    }
  }

  @override
  void dispose() {
    _tmdbController.dispose();
    _tmdbBaseUrlController.dispose();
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
                        final report = await ref
                            .read(sourcesProvider.notifier)
                            .syncSource(src);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(report.summary)),
                          );
                        }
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
                          PopupMenuButton<String>(
                            tooltip: '扫描选项',
                            icon: const Icon(Icons.sync_rounded),
                            onSelected: (value) async {
                              final report = await ref
                                  .read(sourcesProvider.notifier)
                                  .syncSource(
                                    s,
                                    forceRefresh: value == 'force',
                                  );
                              if (!mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(report.summary)),
                              );
                            },
                            itemBuilder: (context) => const [
                              PopupMenuItem(
                                value: 'incremental',
                                child: Text('增量扫描（跳过已匹配）'),
                              ),
                              PopupMenuItem(
                                value: 'force',
                                child: Text('强制重新刮削全部'),
                              ),
                            ],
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
            '海报刮削源',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final mode in ScrapeSourceMode.values)
                  RadioListTile<ScrapeSourceMode>(
                    value: mode,
                    groupValue: _mode,
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      mode.label,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    subtitle: Text(
                      mode.description,
                      style: const TextStyle(
                        fontSize: 11,
                        height: 1.4,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    onChanged: (value) async {
                      if (value == null) return;
                      await ref
                          .read(databaseServiceProvider)
                          .saveScrapeSourceModeValue(value);
                      if (!mounted) return;
                      setState(() => _mode = value);
                      ref.invalidate(scrapeSourceModeProvider);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            '刮削源已切换为「${value.label}」，下次扫描生效',
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _bangumiChecking
                    ? null
                    : () async {
                        setState(() => _bangumiChecking = true);
                        final ok = await ref
                            .read(bangumiServiceProvider)
                            .searchCandidates(query: '进击的巨人', kind: 'tv')
                            .then((v) => v.isNotEmpty)
                            .catchError((_) => false);
                        if (!mounted) return;
                        setState(() => _bangumiChecking = false);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              ok
                                  ? 'Bangumi 连接正常，无需 Key'
                                  : 'Bangumi 连接失败，请检查网络',
                            ),
                          ),
                        );
                      },
                icon: const Icon(Icons.wifi_tethering, size: 18),
                label: Text(_bangumiChecking ? '检测中...' : '测试 Bangumi'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const Text(
            'TMDB（可选）',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _tmdbController,
            decoration: const InputDecoration(
              labelText: 'TMDB API Key (v3 auth)',
              hintText: '选「仅 Bangumi」时可留空',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _tmdbBaseUrlController,
            decoration: const InputDecoration(
              labelText: '自定义 TMDB API 域名（可选）',
              hintText: '如 https://tmdb.example.com/3，留空用官方地址',
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              FilledButton(
                onPressed: _validating
                    ? null
                    : () async {
                        setState(() => _validating = true);
                        final key = _tmdbController.text.trim();
                        final db = ref.read(databaseServiceProvider);
                        final tmdb = ref.read(tmdbServiceProvider);
                        // Save the base URL first so validation hits the mirror.
                        await db.saveTmdbBaseUrl(_tmdbBaseUrlController.text);
                        tmdb.invalidateKey();
                        final ok = await tmdb.validateCredentials(key);
                        if (ok) {
                          await db.saveTmdbApiKey(key);
                          tmdb.invalidateKey();
                        }
                        if (!mounted) return;
                        setState(() => _validating = false);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              ok
                                  ? 'Key 有效，已安全保存'
                                  : 'Key 无效或域名不可达，请检查后重试',
                            ),
                          ),
                        );
                      },
                child: Text(_validating ? '验证中...' : '保存并验证'),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: () async {
                  await ref.read(databaseServiceProvider).clearScrapeCache();
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('刮削缓存已清空，下次扫描会重新请求')),
                  );
                },
                child: const Text('清空刮削缓存'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _LastScanReportCard(),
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

/// Shows the outcome of the last scan so failures are never silent.
class _LastScanReportCard extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final report = ref.watch(syncReportProvider);
    if (report == null) {
      return const SizedBox.shrink();
    }
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '上次扫描结果',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            report.summary,
            style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
          ),
          if (report.apiKeyMissing) ...[
            const SizedBox(height: 6),
            const Text(
              '已选「仅 TMDB」但未配置 API Key，本次只扫描了文件、没有刮削海报。',
              style: TextStyle(fontSize: 12, color: Colors.redAccent),
            ),
          ],
          if (report.failures.isNotEmpty) ...[
            const SizedBox(height: 8),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: EdgeInsets.zero,
              title: Text(
                '${report.failures.length} 个文件未匹配（点开查看）',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.accent,
                ),
              ),
              children: report.failures
                  .map(
                    (f) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            f.fileName,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.textPrimary,
                            ),
                          ),
                          Text(
                            f.reason,
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
        ],
      ),
    );
  }
}
