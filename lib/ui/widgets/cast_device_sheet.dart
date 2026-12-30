import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../models/cast_device.dart';
import '../../models/media_item.dart';
import '../../services/cast/cast_manager.dart';
import '../../services/cast/dlna_service.dart';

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
  bool _scanFailed = false;
  CastStreamMode _streamMode = CastStreamMode.auto;

  /// null = 不带字幕投屏；否则是 `item.subtitles` 的下标。
  int? _subtitleIndex;

  @override
  void initState() {
    super.initState();
    if (widget.item.subtitles.isNotEmpty) _subtitleIndex = 0;
    _scan();
  }

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _scanFailed = false;
    });
    try {
      await ref.read(castManagerProvider.notifier).scanAllDevices();
    } catch (_) {
      if (mounted) _scanFailed = true;
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _showManualAddDialog() async {
    final controller = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfaceElevated,
        title: const Text('手动添加 DLNA 设备'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '设备描述 URL',
            hintText: 'http://192.168.1.50:49152/description.xml 或 192.168.1.50:1900',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('连接探测'),
          ),
        ],
      ),
    );
    controller.dispose();

    if (url == null || url.isEmpty || !mounted) return;
    final dev =
        await ref.read(castManagerProvider.notifier).addManualDlnaDevice(url);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          dev != null ? '已添加设备：${dev.name}' : '未能识别该地址的 DLNA AVTransport 服务（可直接填 192.168.x.x:1900 试单播探测）',
        ),
      ),
    );
  }

  /// 展示每个描述地址的原始返回，便于用一张截图定位设备到底回了什么。
  void _showDescriptionProbes(List<DlnaDescriptionProbe> probes) {
    showDialog<void>(
      context: context,
      builder: (ctx) => _DescriptionProbesDialog(probes: probes),
    );
  }

  @override
  Widget build(BuildContext context) {
    final devices = ref.watch(discoveredDevicesProvider);
    final diagnostics = ref.watch(castDiagnosticsProvider);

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
                IconButton(
                  icon: const Icon(Icons.add_link_rounded),
                  onPressed: _showManualAddDialog,
                  tooltip: '手动输入设备描述URL',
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
            if (_scanFailed)
              const Text('本次搜索未完成，请点右上角刷新重试。')
            else if (diagnostics != null && !_scanning) ...[
              const SizedBox(height: 8),
              Text(
                diagnostics.toSummaryString(),
                style: const TextStyle(
                  fontSize: 11,
                  color: AppTheme.textSecondary,
                ),
              ),
              if (devices.isEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  diagnostics.describeOutcome(),
                  style: const TextStyle(
                    fontSize: 11,
                    height: 1.4,
                    color: AppTheme.accent,
                  ),
                ),
              ],
              if (diagnostics.errors.isNotEmpty) ...[
                const SizedBox(height: 2),
                // 只显示前两条，避免 254 个单播包产生的海量错误刷屏。
                Text(
                  '诊断: ${diagnostics.errors.take(2).join(' | ')}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
              if (diagnostics.probes.isNotEmpty) ...[
                const SizedBox(height: 4),
                InkWell(
                  onTap: () => _showDescriptionProbes(diagnostics.probes),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.bug_report_outlined,
                          size: 14,
                          color: AppTheme.accent,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '查看描述详情（${diagnostics.probes.length} 个地址的原始返回）',
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppTheme.accent,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
            if (widget.item.subtitles.isNotEmpty) ...[
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    const Text(
                      '投屏字幕：',
                      style: TextStyle(
                        fontSize: 13,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(width: 6),
                    _ModeChip(
                      label: '不带',
                      selected: _subtitleIndex == null,
                      onTap: () => setState(() => _subtitleIndex = null),
                    ),
                    for (var i = 0;
                        i < widget.item.subtitles.length && i < 6;
                        i++) ...[
                      const SizedBox(width: 8),
                      _ModeChip(
                        label: widget.item.subtitles[i].language == 'und'
                            ? '字幕${i + 1}'
                            : widget.item.subtitles[i].language.toUpperCase(),
                        selected: _subtitleIndex == i,
                        onTap: () => setState(() => _subtitleIndex = i),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                '字幕能否显示取决于电视是否支持 CaptionInfoEx 外挂字幕；'
                '音轨由电视端按文件默认轨道选择，如需切换请在电视上操作。',
                style: TextStyle(
                  fontSize: 11,
                  height: 1.4,
                  color: AppTheme.textSecondary,
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (devices.isEmpty && !_scanning)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceElevated,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  children: [
                    const Icon(Icons.tv_off,
                        size: 36, color: AppTheme.textSecondary),
                    const SizedBox(height: 10),
                    const Text(
                      '未发现局域网 DLNA 设备',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      '1. 确认手机与电视连接同一 Wi-Fi（路由器勿开 AP 隔离）\n'
                      '2. 如手机开启了 VPN / 科学上网，请先关闭或分流局域网\n'
                      '3. 确认电视已开启 DLNA / 投屏接收端（如乐播投屏等）\n'
                      '4. 极光快投等投屏器需先按遥控器「投屏」键进入接收模式\n'
                      '5. 若仍搜不到，可点右上角图标手动填写设备描述 URL',
                      textAlign: TextAlign.left,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.5,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _showManualAddDialog,
                      icon: const Icon(Icons.add_link_rounded, size: 18),
                      label: const Text('手动输入设备描述 URL'),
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
                              subtitleIndex: _subtitleIndex,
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

/// 「描述详情」弹窗：列出每个 LOCATION 的读取结果，包括设备自己写的
/// serviceType / controlURL 原文和描述 XML 片段（不可见字符已转义）。
class _DescriptionProbesDialog extends StatelessWidget {
  const _DescriptionProbesDialog({required this.probes});

  final List<DlnaDescriptionProbe> probes;

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.of(context).size.height * 0.8;
    return AlertDialog(
      backgroundColor: AppTheme.surfaceElevated,
      title: const Text('描述详情', style: TextStyle(fontSize: 17)),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      content: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight - 140),
        child: SizedBox(
          width: double.maxFinite,
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: probes.length,
            separatorBuilder: (_, __) => const Divider(
              height: 20,
              color: AppTheme.border,
            ),
            itemBuilder: (ctx, i) => _ProbeTile(index: i, probe: probes[i]),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _ProbeTile extends StatelessWidget {
  const _ProbeTile({required this.index, required this.probe});

  final int index;
  final DlnaDescriptionProbe probe;

  @override
  Widget build(BuildContext context) {
    const mono = TextStyle(
      fontSize: 10.5,
      height: 1.45,
      fontFamily: 'monospace',
      color: AppTheme.textSecondary,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              probe.ok ? Icons.check_circle_outline : Icons.error_outline,
              size: 15,
              color: probe.ok ? Colors.greenAccent : Colors.orangeAccent,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '地址 ${index + 1}：${probe.ok ? '已识别' : '未识别'}',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        SelectableText('LOCATION: ${probe.location}', style: mono),
        if (probe.friendlyName != null && probe.friendlyName!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: SelectableText('friendlyName: ${probe.friendlyName}', style: mono),
          ),
        if (probe.deviceType != null && probe.deviceType!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: SelectableText('deviceType: ${probe.deviceType}', style: mono),
          ),
        if (probe.error != null && probe.error!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: SelectableText(
              '错误: ${probe.error}',
              style: mono.copyWith(color: AppTheme.accent),
            ),
          ),
        if (probe.services.isNotEmpty) ...[
          const SizedBox(height: 4),
          const Text(
            '设备声明的服务（原文）:',
            style: TextStyle(fontSize: 11, color: AppTheme.textPrimary),
          ),
          const SizedBox(height: 2),
          for (final s in probe.services)
            Padding(
              padding: const EdgeInsets.only(bottom: 1),
              child: SelectableText('· $s', style: mono),
            ),
        ],
        if (probe.rawSnippet.isNotEmpty) ...[
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppTheme.border),
            ),
            child: SelectableText(probe.rawSnippet, style: mono),
          ),
        ],
      ],
    );
  }
}
