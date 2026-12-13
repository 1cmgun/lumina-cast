import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../models/media_item.dart';
import '../../providers/library_provider.dart';
import '../../services/scraper/media_name_parser.dart';
import '../../services/scraper/tmdb_service.dart';

/// Manual "fix match" screen. The user edits the query, sees scored TMDB hits
/// and picks one; the result is locked so a later rescan cannot overwrite it.
class MatchScreen extends ConsumerStatefulWidget {
  const MatchScreen({super.key, required this.item});

  final MediaItem item;

  @override
  ConsumerState<MatchScreen> createState() => _MatchScreenState();
}

class _MatchScreenState extends ConsumerState<MatchScreen> {
  late final TextEditingController _controller;
  String _kind = 'auto';
  bool _loading = false;
  String? _error;
  List<MetadataCandidate> _results = const [];
  bool _searched = false;

  /// null = let the router decide (auto mode).
  MetadataProvider? _provider;

  @override
  void initState() {
    super.initState();
    final parsed = MediaNameParser.parse(widget.item.fileName);
    _controller = TextEditingController(
      text: widget.item.seriesName ?? parsed.queryTitle,
    );
    if (widget.item.mediaType == MediaType.tvEpisode) {
      _kind = 'tv';
    } else if (widget.item.mediaType == MediaType.movie) {
      _kind = 'movie';
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final query = _controller.text.trim();
    if (query.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
      _searched = true;
    });
    try {
      final kind = _kind == 'auto' ? null : _kind;
      final results = await ref.read(mediaItemsProvider.notifier).search(
            query,
            kind: kind,
            year: widget.item.year,
            provider: _provider,
          );
      if (!mounted) return;
      setState(() {
        _results = results;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _apply(MetadataCandidate candidate) async {
    setState(() => _loading = true);
    try {
      await ref
          .read(mediaItemsProvider.notifier)
          .applyManualMatch(widget.item, candidate);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('重新匹配')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.item.fileName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _controller,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => _search(),
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: '搜索关键词',
                          contentPadding:
                              EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton(
                      onPressed: _loading ? null : _search,
                      child: const Text('搜索'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    _KindChip(
                      label: '自动',
                      selected: _kind == 'auto',
                      onTap: () => setState(() => _kind = 'auto'),
                    ),
                    const SizedBox(width: 8),
                    _KindChip(
                      label: '电影',
                      selected: _kind == 'movie',
                      onTap: () => setState(() => _kind = 'movie'),
                    ),
                    const SizedBox(width: 8),
                    _KindChip(
                      label: '剧集',
                      selected: _kind == 'tv',
                      onTap: () => setState(() => _kind = 'tv'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    _KindChip(
                      label: '智能路由',
                      selected: _provider == null,
                      onTap: () => setState(() => _provider = null),
                    ),
                    const SizedBox(width: 8),
                    _KindChip(
                      label: 'TMDB',
                      selected: _provider == MetadataProvider.tmdb,
                      onTap: () =>
                          setState(() => _provider = MetadataProvider.tmdb),
                    ),
                    const SizedBox(width: 8),
                    _KindChip(
                      label: 'Bangumi',
                      selected: _provider == MetadataProvider.bangumi,
                      onTap: () =>
                          setState(() => _provider = MetadataProvider.bangumi),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                _error!,
                style: const TextStyle(color: Colors.redAccent, fontSize: 12),
              ),
            ),
          Expanded(child: _buildResults()),
        ],
      ),
    );
  }

  Widget _buildResults() {
    if (!_searched) {
      return const Center(
        child: Text(
          '输入片名后点击搜索',
          style: TextStyle(color: AppTheme.textSecondary),
        ),
      );
    }
    if (_loading && _results.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_results.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            '没有搜到结果。\n可以试试去掉季集信息、改用英文名，或换个写法。',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.textSecondary),
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: _results.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final candidate = _results[index];
        final confidence = (candidate.score * 100).clamp(0, 150).toInt();
        return InkWell(
          onTap: _loading ? null : () => _apply(candidate),
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.border),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    width: 56,
                    height: 84,
                    child: candidate.posterUrl != null
                        ? CachedNetworkImage(
                            imageUrl: candidate.posterUrl!,
                            fit: BoxFit.cover,
                          )
                        : Container(
                            color: AppTheme.surfaceElevated,
                            child: const Icon(Icons.movie, size: 22),
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        candidate.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          candidate.providerLabel,
                          candidate.isMovie ? '电影' : '剧集',
                          if (candidate.year != null) '${candidate.year}',
                          if (candidate.originalTitle != null &&
                              candidate.originalTitle != candidate.title)
                            candidate.originalTitle!,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                      if (candidate.overview != null &&
                          candidate.overview!.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          candidate.overview!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            height: 1.4,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ],
                      const SizedBox(height: 6),
                      Text(
                        '匹配度 $confidence%',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: candidate.score >= 0.6
                              ? AppTheme.accent
                              : AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _KindChip extends StatelessWidget {
  const _KindChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? AppTheme.accent.withValues(alpha: 0.18)
              : AppTheme.surfaceElevated,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? AppTheme.accent : AppTheme.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: selected ? AppTheme.accent : AppTheme.textSecondary,
          ),
        ),
      ),
    );
  }
}
