import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../app/shell_back.dart';
import '../../app/theme.dart';
import '../../core/constants.dart';
import '../../models/media_item.dart';
import '../../models/webdav_source.dart';
import '../../providers/library_provider.dart';
import '../../services/scraper/media_name_parser.dart';
import '../../services/storage/database_service.dart';
import '../../services/webdav/webdav_client.dart';
import '../widgets/cast_device_sheet.dart';

class FilesScreen extends ConsumerStatefulWidget {
  const FilesScreen({super.key});

  @override
  ConsumerState<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends ConsumerState<FilesScreen> {
  WebDavSource? _selectedSource;
  String _currentPath = '/';
  final List<String> _pathStack = ['/'];
  List<WebDavEntry> _entries = [];
  bool _loading = false;
  String? _error;

  /// Stable tear-off so the registry can tell this page's handler apart from
  /// a rebuilt one.
  late final bool Function() _shellBackHandler = _handleShellBack;

  @override
  void initState() {
    super.initState();
    ShellBackInterceptors.register(_shellBackHandler);
  }

  @override
  void dispose() {
    ShellBackInterceptors.unregister(_shellBackHandler);
    super.dispose();
  }

  /// The file browser keeps its own in-page history (source -> folder ->
  /// subfolder). The shell asks this first on a back gesture so one press
  /// steps back one level here instead of switching tabs or leaving the app.
  bool _handleShellBack() {
    if (_selectedSource == null) return false;
    _goBack();
    return true;
  }

  Future<void> _openSource(WebDavSource source) async {
    _selectedSource = source;
    _currentPath = source.normalizedRootPath;
    _pathStack
      ..clear()
      ..add(_currentPath);
    await _loadDirectory();
  }

  Future<void> _loadDirectory() async {
    final source = _selectedSource;
    if (source == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });

    final pwd =
        await ref.read(databaseServiceProvider).getSourcePassword(source.id);
    final client = WebDavClient(source: source, password: pwd);
    try {
      final list = await client.listDirectory(_currentPath);
      if (mounted) {
        setState(() {
          _entries = list;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    } finally {
      client.close();
    }
  }

  void _enterDir(String path) {
    _pathStack.add(path);
    _currentPath = path;
    _loadDirectory();
  }

  void _goBack() {
    if (_pathStack.length > 1) {
      _pathStack.removeLast();
      _currentPath = _pathStack.last;
      _loadDirectory();
    } else {
      setState(() {
        _selectedSource = null;
        _entries = [];
      });
    }
  }

  MediaItem _entryToMediaItem(WebDavEntry entry) {
    final source = _selectedSource!;
    final parsed = MediaNameParser.parse(entry.name);
    final subs = <SubtitleTrackInfo>[];
    final dotIdx = entry.name.lastIndexOf('.');
    final base = (dotIdx > 0 ? entry.name.substring(0, dotIdx) : entry.name)
        .toLowerCase();

    for (final other in _entries) {
      if (!other.isDirectory &&
          AppConstants.subtitleExtensions.contains(other.extension) &&
          other.name.toLowerCase().startsWith(base)) {
        subs.add(
          SubtitleTrackInfo(
            name: other.name,
            remotePath: other.path,
            extension: other.extension,
          ),
        );
      }
    }

    return MediaItem(
      id: const Uuid().v5(Namespace.url.value, '${source.id}:${entry.path}'),
      sourceId: source.id,
      remotePath: entry.path,
      fileName: entry.name,
      extension: entry.extension,
      fileSize: entry.size,
      mediaType: parsed.mediaType,
      title: parsed.queryTitle,
      seriesName:
          parsed.mediaType == MediaType.tvEpisode ? parsed.queryTitle : null,
      year: parsed.year,
      seasonNumber: parsed.seasonNumber,
      episodeNumber: parsed.episodeNumber,
      subtitles: subs,
    );
  }

  @override
  Widget build(BuildContext context) {
    final sourcesAsync = ref.watch(sourcesProvider);

    return Scaffold(
      appBar: AppBar(
        leading: _selectedSource != null
            ? IconButton(
                icon: const Icon(Icons.arrow_back_ios_new, size: 18),
                onPressed: _goBack,
              )
            : null,
        title: Text(
          _selectedSource == null ? 'WebDAV 文件源' : _selectedSource!.name,
        ),
        actions: [
          if (_selectedSource != null)
            IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: _loadDirectory,
            ),
        ],
      ),
      body: _selectedSource == null
          ? sourcesAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => Center(child: Text('读取失败: $err')),
              data: (sources) {
                if (sources.isEmpty) {
                  return Center(
                    child: FilledButton.icon(
                      onPressed: () => context.go('/settings'),
                      icon: const Icon(Icons.add),
                      label: const Text('前往添加 WebDAV 数据源'),
                    ),
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: sources.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, idx) {
                    final s = sources[idx];
                    return ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: const BorderSide(color: AppTheme.border),
                      ),
                      tileColor: AppTheme.surface,
                      leading: const CircleAvatar(
                        backgroundColor: AppTheme.surfaceElevated,
                        child: Icon(Icons.dns_rounded, color: AppTheme.accent),
                      ),
                      title: Text(s.name),
                      subtitle: Text(
                        '${s.baseUrl}${s.normalizedRootPath}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _openSource(s),
                    );
                  },
                );
              },
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  color: AppTheme.surface,
                  child: Text(
                    _currentPath,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _error != null
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  '访问失败: $_error',
                                  textAlign: TextAlign.center,
                                  style:
                                      const TextStyle(color: Colors.redAccent),
                                ),
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.all(12),
                              itemCount: _entries.length,
                              separatorBuilder: (_, __) =>
                                  const Divider(height: 1),
                              itemBuilder: (context, index) {
                                final entry = _entries[index];
                                final isVideo = !entry.isDirectory &&
                                    AppConstants.videoExtensions
                                        .contains(entry.extension);

                                return ListTile(
                                  leading: Icon(
                                    entry.isDirectory
                                        ? Icons.folder_rounded
                                        : isVideo
                                            ? Icons.play_circle_fill_rounded
                                            : Icons.insert_drive_file_outlined,
                                    color: entry.isDirectory
                                        ? AppTheme.accentSecondary
                                        : isVideo
                                            ? AppTheme.accent
                                            : AppTheme.textSecondary,
                                  ),
                                  title: Text(
                                    entry.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: entry.isDirectory
                                      ? null
                                      : Text(_formatSize(entry.size)),
                                  trailing: isVideo
                                      ? IconButton(
                                          icon: const Icon(
                                            Icons.cast_rounded,
                                            color: AppTheme.accent,
                                          ),
                                          tooltip: '直接投屏',
                                          onPressed: () {
                                            final media =
                                                _entryToMediaItem(entry);
                                            showCastDeviceSheet(
                                              context,
                                              item: media,
                                            );
                                          },
                                        )
                                      : null,
                                  onTap: () {
                                    if (entry.isDirectory) {
                                      _enterDir(entry.path);
                                    } else if (isVideo) {
                                      final media = _entryToMediaItem(entry);
                                      context.push('/player', extra: media);
                                    }
                                  },
                                );
                              },
                            ),
                ),
              ],
            ),
    );
  }

  String _formatSize(int bytes) {
    if (bytes <= 0) return '';
    const gb = 1024 * 1024 * 1024;
    const mb = 1024 * 1024;
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
    return '${(bytes / mb).toStringAsFixed(1)} MB';
  }
}
