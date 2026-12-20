import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/app_database.dart';
import '../utils/time_formatter.dart';

/// 日常轨传入每条原始记录的开始时间，目标轨只使用目标内的记录 ID。
class UsageLabelSheet extends ConsumerStatefulWidget {
  const UsageLabelSheet({
    super.key,
    required this.record,
    required this.recordIds,
    this.timelineStarts,
  });

  final AppUsageRecord record;
  final List<int> recordIds;
  final List<int>? timelineStarts;

  Future<bool?> show(BuildContext context) {
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      barrierColor: const Color(0x800B1030),
      builder: (_) => this,
    );
  }

  @override
  ConsumerState<UsageLabelSheet> createState() => _UsageLabelSheetState();
}

typedef _Options = ({
  List<UserLabel> labels,
  int? selected,
  bool mixed,
  int? pinned
});

class _UsageLabelSheetState extends ConsumerState<UsageLabelSheet> {
  late Future<_Options> _options = _load();
  bool? _pin;
  bool _saving = false;
  String? _error;

  Future<_Options> _load() async {
    final db = ref.read(databaseProvider);
    final record = widget.record;
    final starts = widget.timelineStarts;
    final ids = starts == null
        ? widget.recordIds
        : await db.timelineRecordIds(record, starts);
    final labels = await db.getAllLabels();
    final mappings = await db.getAllLabelMappingsByRecordIds(ids);
    final byId = {for (final m in mappings) m.recordId: m.labelId};
    final selected = ids.map((id) => byId[id]).toSet();
    return (
      labels: labels,
      selected: selected.length == 1 ? selected.first : null,
      mixed: selected.length > 1,
      pinned:
          starts == null ? null : await db.getPinnedLabelId(record.packageName),
    );
  }

  Future<void> _apply(int? label, bool pin) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(databaseProvider).setSegmentLabel(
            first: widget.record,
            recordIds: widget.recordIds,
            timelineStarts: widget.timelineStarts,
            labelId: label,
            pin: pin,
          );
      if (!mounted) return;
      HapticFeedback.selectionClick();
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is StateError ? '使用记录已同步，请关闭后重新选择时间段。' : '标签保存失败，请再试一次。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final record = widget.record;
    final count = widget.recordIds.length;
    final time =
        '${record.startTime.formatTime()} – ${record.endTime.formatTime()}';
    final duration = record.duration < 60000
        ? '${(record.duration / 1000).ceil()}秒'
        : record.duration.formatDurationShort();
    return PopScope(
      canPop: !_saving,
      child: Material(
        color: colors.surface,
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .78),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Expanded(
                        child: Text(record.appName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleLarge)),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: _saving ? null : () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ]),
                  Text(
                      '$time  ·  $duration${count > 1 ? "  ·  $count 段记录" : ""}',
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: colors.onSurfaceVariant)),
                  const SizedBox(height: 18),
                  FutureBuilder<_Options>(
                    future: _options,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return TextButton.icon(
                            onPressed: () => setState(() => _options = _load()),
                            icon: const Icon(Icons.refresh),
                            label: const Text('标签加载失败，点击重试'));
                      }
                      if (!snapshot.hasData)
                        return const Center(child: CircularProgressIndicator());
                      final data = snapshot.requireData;
                      final pinned = data.pinned != null;
                      final pin = _pin ?? pinned;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (widget.timelineStarts != null) ...[
                            SwitchListTile.adaptive(
                              contentPadding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                              tileColor: colors.surfaceContainerHigh,
                              title: Text('自动标注此应用',
                                  style: theme.textTheme.titleMedium),
                              subtitle: Text(
                                  pin ? '同步时也标注该应用的未标记记录' : '只标注本次选中的时间段',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSurfaceVariant)),
                              value: pin,
                              onChanged: _saving
                                  ? null
                                  : (v) => setState(() => _pin = v),
                            ),
                            const SizedBox(height: 16),
                          ],
                          Text(data.mixed ? '这几段的标签不同，选择后将统一修改' : '选择标签',
                              style: theme.textTheme.titleMedium),
                          const SizedBox(height: 10),
                          if (data.labels.isEmpty) const Text('请先在「设置」中创建标签。'),
                          LayoutBuilder(builder: (context, bounds) {
                            final minWidth =
                                50 + MediaQuery.textScalerOf(context).scale(46);
                            final columns =
                                ((bounds.maxWidth + 8) / (minWidth + 8))
                                    .floor()
                                    .clamp(1, 5);
                            final width =
                                (bounds.maxWidth - 8 * (columns - 1)) / columns;
                            return Wrap(spacing: 8, runSpacing: 10, children: [
                              for (final label in data.labels)
                                SizedBox(
                                    width: width,
                                    child: _LabelChoice(
                                      label: label,
                                      selected: label.id == data.selected,
                                      onTap: _saving
                                          ? null
                                          : () => _apply(label.id, pin),
                                    )),
                            ]);
                          }),
                          if (_saving) const LinearProgressIndicator(),
                          if (_error != null)
                            Text(_error!,
                                style: TextStyle(color: colors.error)),
                          if (data.selected != null ||
                              data.mixed ||
                              pinned) ...[
                            const SizedBox(height: 10),
                            TextButton.icon(
                              onPressed:
                                  _saving ? null : () => _apply(null, false),
                              icon: const Icon(Icons.label_off_outlined,
                                  size: 18),
                              label: Text(pinned ? '清除本段标签并关闭自动标注' : '清除标签',
                                  style: theme.textTheme.labelLarge
                                      ?.copyWith(color: colors.primary)),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 使用标签色做底色，正文只用主题前景色。自选的亮黄色和纯白也要可读。
class _LabelChoice extends StatelessWidget {
  const _LabelChoice(
      {required this.label, required this.selected, required this.onTap});
  final UserLabel label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final glyph = switch (label.emoji) {
      '📚' => Icons.menu_book_rounded,
      '💻' => Icons.work_outline_rounded,
      '🎓' => Icons.school_outlined,
      '🏃' => Icons.directions_run_rounded,
      '😴' => Icons.bedtime_outlined,
      '🎮' => Icons.sports_esports_outlined,
      '💬' => Icons.chat_bubble_outline_rounded,
      '🛒' => Icons.shopping_cart_outlined,
      '📺' => Icons.smart_display_outlined,
      '✨' => Icons.category_outlined,
      _ => Icons.label_outline_rounded,
    };
    final tint = Color(label.color);
    final background = Color.alphaBlend(
        tint.withValues(alpha: selected ? .22 : .11), colors.surface);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(
        color: selected
            ? colors.primary
            : Color.alphaBlend(
                tint.withValues(alpha: .34), colors.outlineVariant),
        width: selected ? 2 : 1,
      ),
    );
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: background,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              if (selected)
                Icon(Icons.check_circle_rounded,
                    size: 18, color: colors.onSurface)
              else if (label.isPreset || label.emoji.isEmpty)
                Icon(glyph,
                    size: 18, color: Color.lerp(tint, colors.onSurface, .43))
              else
                Text(label.emoji, style: const TextStyle(fontSize: 16)),
              const SizedBox(width: 6),
              Flexible(
                  child: Text(label.name,
                      style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.onSurface,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w600))),
            ]),
          ),
        ),
      ),
    );
  }
}
