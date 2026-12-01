import 'package:material_ui/material_ui.dart';
import '../core/app_controller.dart';
import '../theme/doodle_kit.dart';
import '../theme/idj_theme.dart';

/// Mobile-parity Home Top Source Bar Manager (`STV/Views/HomeView.swift` 频道管理):
/// - Mode 0: 快速直达 (instant search + grid jump to any visible/hidden source)
/// - Mode 1: 管理与排序 (drag-to-reorder, pin to top, move up/down, hide/restore sources on Home)
class SourceManageModal extends StatefulWidget {
  final AppController ctrl;
  final VoidCallback onClose;

  const SourceManageModal({
    super.key,
    required this.ctrl,
    required this.onClose,
  });

  @override
  State<SourceManageModal> createState() => _SourceManageModalState();
}

class _SourceManageModalState extends State<SourceManageModal> {
  final _searchCtrl = TextEditingController();
  int _mode = 1; // 0: 快速直达, 1: 管理与排序 (open directly to manage when clicked from 管理)
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  String _typeTag(String type) => switch (type) {
        'shortdrama' => '短剧',
        'comic' => '漫画',
        _ => '影视',
      };

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    final ctrl = widget.ctrl;
    final all = ctrl.allVideoSources;
    final hiddenSet = ctrl.settings.hiddenHomeSources.toSet();
    final visible = all.where((s) => !hiddenSet.contains(s.$1)).toList();
    final hidden = all.where((s) => hiddenSet.contains(s.$1)).toList();
    final q = _query.trim().toLowerCase();

    bool matches((String, String, String) s) =>
        q.isEmpty || s.$2.toLowerCase().contains(q) || s.$1.toLowerCase().contains(q);

    final filteredVisible = visible.where(matches).toList();
    final filteredHidden = hidden.where(matches).toList();

    return GestureDetector(
      onTap: widget.onClose,
      child: Container(
        color: Colors.black.withValues(alpha: 0.62),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(28),
        child: GestureDetector(
          onTap: () {},
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640, maxHeight: 680),
            child: YMDockSurface(
              radius: 22,
              padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Header
                  Row(
                    children: [
                      Icon(Icons.tune_rounded, color: c.accent, size: 20),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '顶部片源管理',
                              style: TextStyle(color: c.text, fontSize: 16.5, fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '首页显示 ${visible.length} 个 · 已收起 ${hidden.length} 个（收起后全局搜索仍可用）',
                              style: TextStyle(color: c.secondary, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      YMControlSurface(
                        circle: true,
                        width: 32,
                        height: 32,
                        onTap: widget.onClose,
                        child: Icon(Icons.close_rounded, color: c.secondary, size: 17),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Mode switcher + search
                  Row(
                    children: [
                      YMSegmentedTabs(
                        labels: const ['快速直达', '管理与排序'],
                        selectedIndex: _mode,
                        onChanged: (i) => setState(() => _mode = i),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: YMTextField(
                          controller: _searchCtrl,
                          placeholder: '筛选片源名称…',
                          leadingIcon: Icons.search_rounded,
                          onChanged: (v) => setState(() => _query = v),
                        ),
                      ),
                    ],
                  ),

                  if (_mode == 1 && (hidden.isNotEmpty || ctrl.settings.homeSourceOrder.isNotEmpty)) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Text(
                          '拖动右侧 ≡ 或点 ↑↓ 调序，收起可精简顶部栏',
                          style: TextStyle(color: c.tertiary, fontSize: 12),
                        ),
                        const Spacer(),
                        if (hidden.isNotEmpty) ...[
                          YMControlSurface(
                            radius: 999,
                            height: 28,
                            padding: const EdgeInsets.symmetric(horizontal: 11),
                            onTap: ctrl.showAllHomeSources,
                            child: Center(
                              widthFactor: 1.0,
                              child: Text('全部显示', style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700)),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        if (ctrl.settings.homeSourceOrder.isNotEmpty)
                          YMControlSurface(
                            radius: 999,
                            height: 28,
                            padding: const EdgeInsets.symmetric(horizontal: 11),
                            onTap: ctrl.resetHomeSourceOrder,
                            child: Center(
                              widthFactor: 1.0,
                              child: Text('恢复默认顺序', style: TextStyle(color: c.secondary, fontSize: 12)),
                            ),
                          ),
                      ],
                    ),
                  ],

                  const SizedBox(height: 14),
                  Divider(color: c.hairline, height: 1),
                  const SizedBox(height: 12),

                  // Content body
                  Flexible(
                    fit: FlexFit.loose,
                    child: _mode == 0
                        ? _buildQuickJump(c, ctrl, filteredVisible, filteredHidden)
                        : _buildManageAndReorder(c, ctrl, visible, filteredVisible, filteredHidden, q.isEmpty),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQuickJump(
    IdjColors c,
    AppController ctrl,
    List<(String, String, String)> visible,
    List<(String, String, String)> hidden,
  ) {
    if (visible.isEmpty && hidden.isEmpty) {
      return Center(child: Text('未匹配到相关片源', style: TextStyle(color: c.tertiary, fontSize: 13.5)));
    }
    return ListView(
      shrinkWrap: true,
      children: [
        if (visible.isNotEmpty) ...[
          Text('首页已显示 (${visible.length})', style: TextStyle(color: c.secondary, fontSize: 12.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: visible.map((s) {
              final active = ctrl.activeSourceId == s.$1;
              return YMControlSurface(
                radius: 12,
                focused: active,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                onTap: () {
                  ctrl.selectHomeSource(s.$1);
                  widget.onClose();
                },
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      s.$2,
                      style: TextStyle(
                        color: active ? c.accent : c.text,
                        fontSize: 13.5,
                        fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(_typeTag(s.$3), style: TextStyle(color: c.tertiary, fontSize: 11)),
                  ],
                ),
              );
            }).toList(),
          ),
        ],
        if (hidden.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text('已从顶栏收起 (${hidden.length} · 点击直接切换)',
              style: TextStyle(color: c.secondary, fontSize: 12.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: hidden.map((s) {
              return YMControlSurface(
                radius: 12,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                onTap: () {
                  ctrl.selectHomeSource(s.$1);
                  widget.onClose();
                },
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.visibility_off_outlined, size: 13, color: c.tertiary),
                    const SizedBox(width: 6),
                    Text(s.$2, style: TextStyle(color: c.secondary, fontSize: 13)),
                  ],
                ),
              );
            }).toList(),
          ),
        ],
      ],
    );
  }

  Widget _buildManageAndReorder(
    IdjColors c,
    AppController ctrl,
    List<(String, String, String)> fullVisible,
    List<(String, String, String)> filteredVisible,
    List<(String, String, String)> filteredHidden,
    bool canDragReorder,
  ) {
    void moveStep(String id, int delta) {
      final ids = fullVisible.map((e) => e.$1).toList();
      final idx = ids.indexOf(id);
      if (idx == -1) return;
      final next = (idx + delta).clamp(0, ids.length - 1);
      if (next == idx) return;
      final item = ids.removeAt(idx);
      ids.insert(next, item);
      final hiddenIds = ctrl.allVideoSources
          .map((e) => e.$1)
          .where((k) => !ids.contains(k))
          .toList();
      ctrl.setHomeSourceOrder([...ids, ...hiddenIds]);
    }

    return ListView(
      shrinkWrap: true,
      children: [
        if (filteredVisible.isNotEmpty) ...[
          Row(
            children: [
              Text('首页已显示 (${filteredVisible.length})',
                  style: TextStyle(color: c.secondary, fontSize: 12.5, fontWeight: FontWeight.w700)),
              const Spacer(),
              if (canDragReorder)
                Text('支持拖拽排序', style: TextStyle(color: c.tertiary, fontSize: 11.5)),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              color: c.surface.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: c.hairline),
            ),
            child: canDragReorder
                ? ReorderableListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    buildDefaultDragHandles: false,
                    itemCount: filteredVisible.length,
                    onReorderItem: (oldIndex, newIndex) {
                      final ids = fullVisible.map((e) => e.$1).toList();
                      final moved = ids.removeAt(oldIndex);
                      ids.insert(newIndex, moved);
                      final hiddenIds = ctrl.allVideoSources
                          .map((e) => e.$1)
                          .where((k) => !ids.contains(k))
                          .toList();
                      ctrl.setHomeSourceOrder([...ids, ...hiddenIds]);
                    },
                    itemBuilder: (_, i) {
                      final s = filteredVisible[i];
                      return _buildVisibleRow(
                        key: ValueKey('vis_${s.$1}'),
                        c: c,
                        ctrl: ctrl,
                        source: s,
                        index: i,
                        total: filteredVisible.length,
                        showDragHandle: true,
                        onMoveUp: () => moveStep(s.$1, -1),
                        onMoveDown: () => moveStep(s.$1, 1),
                      );
                    },
                  )
                : Column(
                    children: List.generate(filteredVisible.length, (i) {
                      final s = filteredVisible[i];
                      return _buildVisibleRow(
                        key: ValueKey('vis_${s.$1}'),
                        c: c,
                        ctrl: ctrl,
                        source: s,
                        index: i,
                        total: filteredVisible.length,
                        showDragHandle: false,
                        onMoveUp: () => moveStep(s.$1, -1),
                        onMoveDown: () => moveStep(s.$1, 1),
                      );
                    }),
                  ),
          ),
        ],
        if (filteredHidden.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text('已从顶栏收起 (${filteredHidden.length} · 搜索仍可用)',
              style: TextStyle(color: c.secondary, fontSize: 12.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              color: c.surface.withValues(alpha: 0.52),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: c.hairline),
            ),
            child: Column(
              children: List.generate(filteredHidden.length, (i) {
                final s = filteredHidden[i];
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: i < filteredHidden.length - 1
                      ? BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline)))
                      : null,
                  child: Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                s.$2,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: c.secondary, fontSize: 13.5, fontWeight: FontWeight.w600),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: c.elevated.withValues(alpha: 0.7),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(_typeTag(s.$3), style: TextStyle(color: c.tertiary, fontSize: 11)),
                            ),
                          ],
                        ),
                      ),
                      YMControlSurface(
                        radius: 999,
                        height: 28,
                        focused: true,
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        onTap: () => ctrl.setHomeSourceHidden(s.$1, false),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.add_rounded, size: 14, color: c.accent),
                            const SizedBox(width: 3),
                            Text('放回首页', style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildVisibleRow({
    required Key key,
    required IdjColors c,
    required AppController ctrl,
    required (String, String, String) source,
    required int index,
    required int total,
    required bool showDragHandle,
    required VoidCallback onMoveUp,
    required VoidCallback onMoveDown,
  }) {
    final active = ctrl.activeSourceId == source.$1;
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: index < total - 1
          ? BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline)))
          : null,
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: active ? c.accent : c.tertiary.withValues(alpha: 0.4),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    source.$2,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: active ? c.accent : c.text,
                      fontSize: 13.5,
                      fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: c.elevated.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(_typeTag(source.$3), style: TextStyle(color: c.secondary, fontSize: 11)),
                ),
              ],
            ),
          ),
          if (index > 0)
            _SmallActionIcon(
              icon: Icons.vertical_align_top_rounded,
              tooltip: '置顶到最前',
              onTap: () => ctrl.pinHomeSourceToTop(source.$1),
            ),
          _SmallActionIcon(
            icon: Icons.keyboard_arrow_up_rounded,
            tooltip: '上移',
            dimmed: index == 0,
            onTap: index > 0 ? onMoveUp : null,
          ),
          _SmallActionIcon(
            icon: Icons.keyboard_arrow_down_rounded,
            tooltip: '下移',
            dimmed: index >= total - 1,
            onTap: index < total - 1 ? onMoveDown : null,
          ),
          const SizedBox(width: 4),
          YMControlSurface(
            radius: 999,
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            tooltip: '从首页顶栏隐藏（全局搜索仍可用）',
            onTap: () => ctrl.setHomeSourceHidden(source.$1, true),
            child: Center(
              widthFactor: 1.0,
              child: Text('收起', style: TextStyle(color: c.secondary, fontSize: 11.5)),
            ),
          ),
          if (showDragHandle) ...[
            const SizedBox(width: 6),
            ReorderableDragStartListener(
              index: index,
              child: MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  child: Icon(Icons.drag_handle_rounded, color: c.tertiary, size: 18),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SmallActionIcon extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool dimmed;
  final VoidCallback? onTap;

  const _SmallActionIcon({
    required this.icon,
    required this.tooltip,
    this.dimmed = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: onTap != null ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          onTap: onTap,
          child: Opacity(
            opacity: dimmed ? 0.28 : 0.85,
            child: SizedBox(
              width: 28,
              height: 28,
              child: Icon(icon, size: 17, color: c.text),
            ),
          ),
        ),
      ),
    );
  }
}
