import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/constants.dart';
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

  String _tmdbCheckMessage(CredentialCheck check) {
    if (check.ok) return 'Key 有效，已安全保存';
    if (!check.reachable) {
      return '已保存，但暂时连不上 TMDB（网络或自定义域名不可达），无法联网校验；'
          '网络恢复后会自动生效';
    }
    if (check.statusCode == 404) {
      return '已保存，但自定义域名返回 404，请检查域名是否带 /3 后缀';
    }
    return '已保存，但 TMDB 返回 ${check.statusCode ?? "错误"}：Key 可能无效或已失效';
  }

  Future<void> _saveTmdbKey() async {
    if (_validating) return;
    setState(() => _validating = true);
    final key = _tmdbController.text.trim();
    final db = ref.read(databaseServiceProvider);
    final tmdb = ref.read(tmdbServiceProvider);
    String? error;
    CredentialCheck? check;
    try {
      // Save the base URL first so validation hits the mirror.
      await db.saveTmdbBaseUrl(_tmdbBaseUrlController.text);
      tmdb.invalidateKey();
      // Persist the key *before* probing TMDB. Typing a key on a TV remote is
      // painful and the network may be blocked or offline; a failed probe
      // must never throw the key away. Validation only decides what the toast
      // says, not whether the key is kept. An empty field clears the key.
      await db.saveTmdbApiKey(key);
      tmdb.invalidateKey();
      check = await tmdb.checkCredentials(key);
    } catch (e) {
      error = e.toString();
    } finally {
      if (mounted) setState(() => _validating = false);
    }
    if (!mounted) return;
    final message = error != null
        ? '保存失败：$error'
        : key.isEmpty
            ? '已清空 TMDB Key'
            : _tmdbCheckMessage(check!);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        action: error != null || key.isEmpty || check == null || check.ok
            ? null
            : SnackBarAction(
                label: '查看说明',
                onPressed: () {
                  if (!mounted) return;
                  showDialog<void>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      backgroundColor: AppTheme.surface,
                      title: const Text('关于 TMDB 验证'),
                      content: const Text(
                        'Key 已保存。\n\n'
                        '· 如果提示连不上：多半是网络到不了 api.themoviedb.org，'
                        '可在上方填写可用的镜像域名后再试。\n'
                        '· 如果提示无效：Key 被 TMDB 拒绝（401），请确认复制的是 v3 auth key。\n'
                        '· 没填 Key 也能用：刮削会自动改用 Bangumi，不会因为缺 Key 而整库刮不出来。',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('知道了'),
                        ),
                      ],
                    ),
                  );
                },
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
                onPressed: _validating ? null : _saveTmdbKey,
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
          const SizedBox(height: 20),
          Center(
            child: Text(
              '${AppConstants.appName} ${AppConstants.appVersion}',
              style: const TextStyle(
                fontSize: 12,
                color: AppTheme.textSecondary,
              ),
            ),
          ),
          const SizedBox(height: 12),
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
              '已选「仅 TMDB」但未配置 API Key，本次已改用 Bangumi 刮削。',
              style: TextStyle(fontSize: 12, color: Colors.redAccent),
            ),
          ] else if (report.tmdbSkipped) ...[
            const SizedBox(height: 6),
            const Text(
              '未配置 TMDB API Key，本次刮削只使用了 Bangumi；填上 Key 后可命中更多电影与欧美剧。',
              style: TextStyle(fontSize: 12, color: AppTheme.accent),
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
