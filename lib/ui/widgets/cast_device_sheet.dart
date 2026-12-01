import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../models/cast_device.dart';
import '../../models/media_item.dart';
import '../../services/cast/cast_manager.dart';

Future<void> showCastDeviceSheet(
  BuildContext context, {
  required MediaItem item,
  Duration? startFrom,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppTheme.surface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _CastDeviceSheet(item: item, startFrom: startFrom),
  );
}

class _CastDeviceSheet extends ConsumerStatefulWidget {
  const _CastDeviceSheet({required this.item, this.startFrom});

  final MediaItem item;
  final Duration? startFrom;

  @override
  ConsumerState<_CastDeviceSheet> createState() => _CastDeviceSheetState();
}

class _CastDeviceSheetState extends ConsumerState<_CastDeviceSheet> {
  bool _scanning = true;
  CastStreamMode _streamMode = CastStreamMode.auto;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  Future<void> _scan() async {
    setState(() => _scanning = true);
    await ref.read(castManagerProvider.notifier).scanAllDevices();
    if (mounted) {
      setState(() => _scanning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final devices = ref.watch(discoveredDevicesProvider);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: AppTheme.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                const Icon(Icons.cast_connected, color: AppTheme.accent),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    '选择投屏设备',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ),
                if (_scanning)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  IconButton(
                    icon: const Icon(Icons.refresh),
                    onPressed: _scan,
                    tooltip: '重新搜索',
                  ),
              ],
            ),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  const Text(
                    '流模式：',
                    style: TextStyle(
                      fontSize: 13,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  _ModeChip(
                    label: '自动',
                    selected: _streamMode == CastStreamMode.auto,
                    onTap: () =>
                        setState(() => _streamMode = CastStreamMode.auto),
                  ),
                  const SizedBox(width: 8),
                  _ModeChip(
                    label: '代理直连',
                    selected: _streamMode == CastStreamMode.directProxy,
                    onTap: () => setState(
                        () => _streamMode = CastStreamMode.directProxy),
                  ),
                  const SizedBox(width: 8),
                  _ModeChip(
                    label: 'HLS 兼容',
                    selected: _streamMode == CastStreamMode.hlsTranscode,
                    onTap: () => setState(
                        () => _streamMode = CastStreamMode.hlsTranscode),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (devices.isEmpty && !_scanning)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Column(
                  children: [
                    Icon(Icons.tv_off, size: 36, color: AppTheme.textSecondary),
                    SizedBox(height: 10),
                    Text(
                      '未发现局域网设备',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      '请确保手机与电视连接同一 Wi-Fi，并已授予本地网络权限',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: devices.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final dev = devices[index];
                    return ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: const BorderSide(color: AppTheme.border),
                      ),
                      tileColor: AppTheme.surfaceElevated,
                      leading: CircleAvatar(
                        backgroundColor: AppTheme.accent.withValues(alpha: 0.16),
                        child: Icon(
                          _iconForProtocol(dev.protocol),
                          color: AppTheme.accent,
                          size: 20,
                        ),
                      ),
                      title: Text(
                        dev.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w500,
                          color: AppTheme.textPrimary,
                        ),
                      ),
                      subtitle: Text(
                        '${dev.protocolLabel}${dev.modelName != null ? " · ${dev.modelName}" : ""}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                      trailing: const Icon(
                        Icons.play_arrow_rounded,
                        color: AppTheme.accent,
                      ),
                      onTap: () async {
                        Navigator.of(context).pop();
                        await ref
                            .read(castManagerProvider.notifier)
                            .startCasting(
                              device: dev,
                              item: widget.item,
                              startFrom: widget.startFrom,
                              streamMode: _streamMode,
                            );
                        if (context.mounted) {
                          context.push('/cast-remote');
                        }
                      },
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  IconData _iconForProtocol(CastProtocol protocol) {
    switch (protocol) {
      case CastProtocol.dlna:
        return Icons.tv_rounded;
      case CastProtocol.airplay:
        return Icons.airplay_rounded;
      case CastProtocol.chromecast:
        return Icons.cast_rounded;
    }
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
      selectedColor: AppTheme.accent.withValues(alpha: 0.22),
      labelStyle: TextStyle(
        fontSize: 12,
        color: selected ? AppTheme.accent : AppTheme.textSecondary,
      ),
      side: BorderSide(
        color: selected ? AppTheme.accent : AppTheme.border,
      ),
    );
  }
}
