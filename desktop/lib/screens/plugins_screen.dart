import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/doodle_kit.dart';
import '../theme/idj_theme.dart';
import '../theme/motion_kit.dart';
import '../widgets/desktop_chrome.dart';
import '../widgets/pc_management_dialogs.dart';
import 'detail_actor_screens.dart';
import 'music_now_playing_overlay.dart';

/// Complete Mobile-Parity Profile + Plugin Workbench (`我的 / 片源`):
/// 4 sub-tabs: 片库与账号 (QR Login + History + Favorites) / 插件与订阅 / 运行日志 / 设置与同步.
class PluginsScreen extends StatefulWidget {
  final AppController ctrl;
  const PluginsScreen({super.key, required this.ctrl});

  @override
  State<PluginsScreen> createState() => _PluginsScreenState();
}

class _PluginsScreenState extends State<PluginsScreen> {
  final _wdUrlCtrl = TextEditingController();
  final _wdUserCtrl = TextEditingController();
  final _wdPassCtrl = TextEditingController();
  final _pluginSearchCtrl = TextEditingController();
  final _subSearchCtrl = TextEditingController();
  final _cmsSearchCtrl = TextEditingController();
  int _subTab = 0; // 0: 片库与账号, 1: 插件与订阅, 2: 运行日志, 3: 设置与同步
  int _subTabDir = 1;
  String? _selectedLogPluginId;

  void _selectSubTab(int next) {
    if (next == _subTab) return;
    setState(() {
      _subTabDir = next > _subTab ? 1 : -1;
      _subTab = next;
    });
  }

  // Scheme B: Channel-Folded Plugin Workbench state
  int _pluginMode = 0; // 0: 频道工作台, 1: 订阅源, 2: 采集站
  String _pluginSearch = '';
  String _pluginFilter = 'all'; // all | enabled | disabled | broken | login | adult
  String _subSearch = '';
  String _cmsSearch = '';
  String _cmsFilter = 'all'; // all | enabled | disabled | adult
  bool _batchMode = false;
  final Set<String> _selectedIds = {};
  final Set<String> _collapsedBuckets = {};
  final Set<String> _autoCollapsedBuckets = {};

  @override
  void initState() {
    super.initState();
    final wd = widget.ctrl.settings.webdav;
    if (wd != null) {
      _wdUrlCtrl.text = (wd['url'] ?? '').toString();
      _wdUserCtrl.text = (wd['username'] ?? '').toString();
      _wdPassCtrl.text = (wd['password'] ?? '').toString();
    }
  }

  @override
  void dispose() {
    _wdUrlCtrl.dispose();
    _wdUserCtrl.dispose();
    _wdPassCtrl.dispose();
    _pluginSearchCtrl.dispose();
    _subSearchCtrl.dispose();
    _cmsSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickPluginFile() async {
    final res = await FilePicker.platform.pickFiles(
      type: Platform.isMacOS ? FileType.any : FileType.custom,
      allowedExtensions: Platform.isMacOS ? null : ['idjplugin', 'idjbackup', 'json', 'js', 'm3u', 'm3u8'],
    );
    final path = res?.files.single.path;
    if (path != null) await widget.ctrl.handleDroppedFile(path);
  }

  Future<void> _exportBackup() async {
    final path = await FilePicker.platform.saveFile(
      dialogTitle: '导出跨端 .idjbackup 备份',
      fileName: 'iDuanJu-Desktop.idjbackup',
    );
    if (path != null && widget.ctrl.core != null) {
      try {
        await widget.ctrl.core!.invoke('backup.export_file', {'path': path});
        widget.ctrl.showToast('备份已导出至 $path');
      } catch (e) {
        widget.ctrl.showToast('导出失败：$e');
      }
    }
  }

  Future<void> _importBackup() async {
    final res = await FilePicker.platform.pickFiles(
      type: Platform.isMacOS ? FileType.any : FileType.custom,
      allowedExtensions: Platform.isMacOS ? null : ['idjbackup'],
    );
    final path = res?.files.single.path;
    if (path != null) await widget.ctrl.handleDroppedFile(path);
  }

  Future<void> _openAddPluginModal({int initialTab = 0}) async {
    await showDialog<bool>(
      context: context,
      builder: (_) => AddPluginOrCmsDialog(ctrl: widget.ctrl, initialTab: initialTab),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    final ctrl = widget.ctrl;

    return Padding(
      padding: const EdgeInsets.fromLTRB(92, 62, 32, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IdjSlidingCapsuleTabs(
                itemCount: 4,
                selectedIndex: _subTab,
                height: 34,
                spacing: 8,
                capsuleColor: c.accentSoft,
                capsuleBorderColor: c.accentLine,
                itemBuilder: (idx, active) {
                  final label = switch (idx) {
                    0 => '片库与账号',
                    1 => '插件与订阅 (${ctrl.plugins.length})',
                    2 => '运行日志',
                    _ => '设置与同步',
                  };
                  return MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        _selectSubTab(idx);
                        if (idx == 2) ctrl.refreshLogs();
                      },
                      child: Container(
                        height: 34,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        child: Text(
                          label,
                          style: TextStyle(
                            color: active ? c.text : c.secondary,
                            fontSize: 13.5,
                            fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              const Spacer(),
              YMAsyncButton(
                label: '导入本地文件 / 备份',
                loadingLabel: '导入中…',
                icon: Icons.folder_open_rounded,
                height: 34,
                onPressed: _pickPluginFile,
              ),
              const SizedBox(width: 8),
              YMAsyncButton(
                label: '添加插件 / 订阅',
                icon: Icons.add_rounded,
                filled: true,
                height: 34,
                onPressed: () => _openAddPluginModal(initialTab: 0),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(
            child: IdjDirectionalSwitcher(
              direction: _subTabDir,
              duration: IdjMotion.capsule,
              child: KeyedSubtree(
                key: ValueKey('plugins_sub_$_subTab'),
                child: switch (_subTab) {
                  0 => _buildLibraryAndAccounts(c, ctrl),
                  1 => _buildPluginsAndSubscriptions(c, ctrl),
                  2 => _buildLogsConsole(c, ctrl),
                  _ => _buildSettingsAndSync(c, ctrl),
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ==================== 0. 片库与账号 (Accounts QR Login + History + Favorites) ====================

  Widget _buildLibraryAndAccounts(IdjColors c, AppController ctrl) {
    final loginPlugins = ctrl.loginCapablePlugins;
    return ListView(
      padding: const EdgeInsets.only(bottom: 92),
      children: [
        if (loginPlugins.isNotEmpty) ...[
          YMDoodleSectionHeader(title: '插件账号与云同步', note: '${loginPlugins.length} 个支持登录的插件'),
          const SizedBox(height: 12),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: loginPlugins.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: 14,
              mainAxisSpacing: 12,
              mainAxisExtent: 96,
            ),
            itemBuilder: (_, i) {
              final pl = loginPlugins[i];
              final prof = ctrl.accountProfiles[pl.id];
              return YMDockSurface(
                radius: 16,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(
                  children: [
                    if (prof != null) ...[
                      ClipOval(
                        child: prof.avatarUrl.isNotEmpty
                            ? Image.network(prof.avatarUrl, width: 44, height: 44, fit: BoxFit.cover,
                                gaplessPlayback: true,
                                errorBuilder: (_, _, _) => _CircleBadge(prof.nickname.isNotEmpty ? prof.nickname[0] : 'U'))
                            : _CircleBadge(prof.nickname.isNotEmpty ? prof.nickname[0] : 'U'),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(prof.nickname,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: c.text, fontSize: 14.5, fontWeight: FontWeight.w700)),
                                ),
                                const SizedBox(width: 6),
                                Text(pl.name, style: TextStyle(color: c.accent, fontSize: 11.5, fontWeight: FontWeight.w700)),
                                if (prof.vipLabel.isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  Text(prof.vipLabel,
                                      style: TextStyle(color: c.accentWarm, fontSize: 11, fontWeight: FontWeight.w800)),
                                ],
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              [
                                if (prof.id.isNotEmpty) 'ID:${prof.id}',
                                if (prof.subtitle.isNotEmpty) prof.subtitle,
                                if (prof.lastSyncNote.isNotEmpty) prof.lastSyncNote,
                                if (prof.cookieCount > 0) '会话 ${prof.cookieCount} 项',
                              ].isNotEmpty
                                  ? [
                                      if (prof.id.isNotEmpty) 'ID:${prof.id}',
                                      if (prof.subtitle.isNotEmpty) prof.subtitle,
                                      if (prof.lastSyncNote.isNotEmpty) prof.lastSyncNote,
                                      if (prof.cookieCount > 0) '会话 ${prof.cookieCount} 项',
                                    ].join(' · ')
                                  : '已连接，观看进度与收藏自动同步',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: c.secondary, fontSize: 11.5),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      YMAsyncButton(
                        label: '同步',
                        loadingLabel: '同步中',
                        focused: true,
                        height: 30,
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        onPressed: () => ctrl.syncAccount(pl.id),
                      ),
                      const SizedBox(width: 6),
                      YMAsyncButton(
                        label: '退出',
                        loadingLabel: '退出中',
                        danger: true,
                        height: 30,
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        onPressed: () => ctrl.logoutAccount(pl.id),
                      ),
                    ] else ...[
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(color: c.accentSoft, shape: BoxShape.circle),
                        child: Icon(
                          pl.supportsQrLogin ? Icons.qr_code_scanner_rounded : Icons.login_rounded,
                          color: c.accent,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${pl.name} 登录',
                                style: TextStyle(color: c.text, fontSize: 14.5, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 2),
                            Text(
                              pl.supportsQrLogin ? '支持扫码与浏览器 Cookie 登录，同步进度与收藏' : '支持浏览器打开官网并导入 Cookie 登录同步',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: c.secondary, fontSize: 11.5),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      YMAsyncButton(
                        label: pl.supportsQrLogin ? '去扫码' : '去登录',
                        filled: true,
                        height: 32,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        onPressed: () async {
                          await showDialog(
                            context: context,
                            builder: (_) => QrLoginDialog(
                              ctrl: ctrl,
                              pluginId: pl.id,
                              pluginName: pl.name,
                              supportsQr: pl.supportsQrLogin,
                              loginUrl: pl.resolvedLoginUrl,
                            ),
                          );
                        },
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 26),
        ],

        // Watch History
        YMDoodleSectionHeader(
          title: '观看历史',
          note: '${ctrl.history.length} 条',
          trailing: ctrl.history.isNotEmpty
              ? YMAsyncButton(
                  label: '清空历史',
                  loadingLabel: '清空中…',
                  height: 30,
                  onPressed: ctrl.clearHistory,
                )
              : null,
        ),
        const SizedBox(height: 12),
        if (ctrl.history.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Text('暂无观看记录，播放任意剧集后会自动记录续播位置。', style: TextStyle(color: c.secondary, fontSize: 13)),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: ctrl.history.take(12).length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 4,
              crossAxisSpacing: 14,
              mainAxisSpacing: 12,
              childAspectRatio: 2.35,
            ),
            itemBuilder: (_, i) {
              final h = ctrl.history[i];
              return YMDockSurface(
                radius: 14,
                padding: const EdgeInsets.all(8),
                child: Row(
                  children: [
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => ctrl.openMedia(MediaItem(
                          id: h.sid.contains(':') ? h.sid.split(':').sublist(1).join(':') : h.sid,
                          pluginId: h.pluginId,
                          title: h.title,
                          cover: h.cover,
                        )),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: h.cover.isNotEmpty
                              ? Image.network(h.cover, width: 52, height: 70, fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) => Container(width: 52, height: 70, color: c.surface))
                              : Container(width: 52, height: 70, color: c.surface),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: GestureDetector(
                        onTap: () => ctrl.openMedia(MediaItem(
                          id: h.sid.contains(':') ? h.sid.split(':').sublist(1).join(':') : h.sid,
                          pluginId: h.pluginId,
                          title: h.title,
                          cover: h.cover,
                        )),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(h.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: c.text, fontSize: 13.5, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 3),
                            Text(h.epTitle ?? '第 ${h.ep} 集', style: TextStyle(color: c.accent, fontSize: 11.5)),
                          ],
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => ctrl.removeHistory(h.sid),
                      icon: Icon(Icons.close_rounded, color: c.tertiary, size: 16),
                    ),
                  ],
                ),
              );
            },
          ),

        const SizedBox(height: 26),
        YMDoodleSectionHeader(title: '我的收藏', note: '${ctrl.favorites.length} 部'),
        const SizedBox(height: 12),
        if (ctrl.favorites.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Text('在首页头图、详情页或播放器中点击 ♥ 即可收藏剧集。', style: TextStyle(color: c.secondary, fontSize: 13)),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: ctrl.favorites.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 6,
              crossAxisSpacing: 14,
              mainAxisSpacing: 18,
              childAspectRatio: 0.60,
            ),
            itemBuilder: (_, i) {
              final f = ctrl.favorites[i];
              final item = MediaItem(
                id: f.sid.contains(':') ? f.sid.split(':').sublist(1).join(':') : f.sid,
                pluginId: f.pluginId,
                title: f.title,
                cover: f.cover,
              );
              return Stack(
                children: [
                  MediaPosterCard(item: item, onTap: () => ctrl.openDetail(item)),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: YMControlSurface(
                      circle: true,
                      onMedia: true,
                      width: 28,
                      height: 28,
                      onTap: () => ctrl.toggleFavoriteItem(item),
                      child: Icon(Icons.favorite_rounded, color: c.favorite, size: 14),
                    ),
                  ),
                ],
              );
            },
          ),
      ],
    );
  }

  // ==================== 1. 插件与订阅 (Scheme B: 频道折叠工作台) ====================

  static const List<String> _bucketOrder = ['shortdrama', 'novel', 'comic', 'music', 'video', 'live', 'other'];

  String _bucketKeyFor(String type) => switch (type) {
        'shortdrama' => 'shortdrama',
        'novel' => 'novel',
        'comic' => 'comic',
        'music' => 'music',
        'video' => 'video',
        'live' => 'live',
        _ => 'other',
      };

  (String label, IconData icon, Color tint) _bucketMeta(IdjColors c, String key) => switch (key) {
        'shortdrama' => ('短剧', Icons.bolt_rounded, c.accent),
        'novel' => ('小说', Icons.menu_book_rounded, c.dark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB)),
        'comic' => ('漫画', Icons.auto_stories_rounded, c.dark ? const Color(0xFFA78BFA) : const Color(0xFF7C3AED)),
        'music' => ('音乐', Icons.music_note_rounded, c.favorite),
        'video' => ('长视频', Icons.movie_rounded, c.accentWarm),
        'live' => ('直播', Icons.live_tv_rounded, c.danger),
        _ => ('其他', Icons.extension_rounded, c.secondary),
      };

  bool _isBucketCollapsed(String key, int count) {
    if (_pluginSearch.trim().isNotEmpty || _pluginFilter != 'all') return false;
    if (_collapsedBuckets.contains(key)) return true;
    if (count > 8 && !_autoCollapsedBuckets.contains(key)) {
      _autoCollapsedBuckets.add(key);
      _collapsedBuckets.add(key);
      return true;
    }
    return false;
  }

  String _formatRelativeTime(int ms) {
    if (ms <= 0) return '未同步';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
    if (diff.inHours < 24) return '${diff.inHours} 小时前';
    if (diff.inDays < 7) return '${diff.inDays} 天前';
    return '${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
  }

  Future<bool> _confirmDangerDialog({
    required IdjColors c,
    required String title,
    required String message,
    String confirmLabel = '确认卸载',
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: c.hairline),
        ),
        title: Text(title, style: TextStyle(color: c.text, fontSize: 16, fontWeight: FontWeight.w800)),
        content: Text(message, style: TextStyle(color: c.secondary, fontSize: 13.5, height: 1.5)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: TextStyle(color: c.secondary)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(confirmLabel, style: TextStyle(color: c.danger, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Widget _buildPluginsAndSubscriptions(IdjColors c, AppController ctrl) {
    final showCmsTab = ctrl.settings.enableMaccms || ctrl.maccmsSites.isNotEmpty;
    final activeMode = (!showCmsTab && _pluginMode == 2) ? 0 : _pluginMode;

    final totalPlugins = ctrl.plugins.length;
    final enabledPlugins = ctrl.plugins.where((p) => p.enabled).length;
    final brokenPlugins = ctrl.plugins.where((p) => (p.lastError ?? '').trim().isNotEmpty).length;
    final totalSubPlugins = ctrl.subscriptions.fold<int>(0, (acc, s) => acc + s.pluginCount);

    // Prune stale selections when plugins were removed
    final installedIds = ctrl.plugins.map((e) => e.id).toSet();
    _selectedIds.removeWhere((id) => !installedIds.contains(id));

    return Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 1. 3-Card Health Overview Strip
            Row(
              children: [
                Expanded(
                  child: _buildHealthCard(
                    c,
                    label: '已启用 / 总计',
                    value: '$enabledPlugins',
                    suffix: ' / $totalPlugins',
                    sub: totalPlugins == 0 ? '零内置空壳 · 点击右上角导入' : '覆盖 ${_countActiveBuckets(ctrl.plugins)} 个内容频道',
                    dotColor: enabledPlugins > 0 ? c.ok : c.tertiary,
                    active: activeMode == 0 && _pluginFilter == 'enabled',
                    onTap: () => setState(() {
                      _pluginMode = 0;
                      _pluginFilter = _pluginFilter == 'enabled' ? 'all' : 'enabled';
                    }),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _buildHealthCard(
                    c,
                    label: '运行异常',
                    value: '$brokenPlugins',
                    suffix: brokenPlugins == 0 ? '' : ' 个',
                    sub: brokenPlugins == 0 ? '所有已测试插件健康正常' : '点击立即定位异常插件',
                    dotColor: brokenPlugins > 0 ? c.danger : c.ok,
                    valueColor: brokenPlugins > 0 ? c.danger : c.text,
                    active: activeMode == 0 && _pluginFilter == 'broken',
                    onTap: () => setState(() {
                      _pluginMode = 0;
                      _pluginFilter = _pluginFilter == 'broken' ? 'all' : 'broken';
                    }),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _buildHealthCard(
                    c,
                    label: '插件订阅源',
                    value: '${ctrl.subscriptions.length}',
                    suffix: ' 个',
                    sub: ctrl.subscriptions.isEmpty
                        ? '支持 subscription.json 自动同步'
                        : '累计关联 $totalSubPlugins 个插件包',
                    dotColor: ctrl.subscriptions.isNotEmpty ? c.accent : c.tertiary,
                    active: activeMode == 1,
                    onTap: () => setState(() {
                      _pluginMode = 1;
                      _batchMode = false;
                      _selectedIds.clear();
                    }),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // 2. Mode Switcher + Compact Workbench Actions
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: c.hairline),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildModePill(c, '频道工作台', count: totalPlugins, active: activeMode == 0, onTap: () {
                        setState(() => _pluginMode = 0);
                      }),
                      _buildModePill(c, '订阅源', count: ctrl.subscriptions.length, active: activeMode == 1, onTap: () {
                        setState(() {
                          _pluginMode = 1;
                          _batchMode = false;
                          _selectedIds.clear();
                        });
                      }),
                      if (showCmsTab)
                        _buildModePill(c, '采集站', count: ctrl.maccmsSites.length, active: activeMode == 2, onTap: () {
                          setState(() {
                            _pluginMode = 2;
                            _batchMode = false;
                            _selectedIds.clear();
                          });
                        }),
                    ],
                  ),
                ),
                const Spacer(),
                if (activeMode == 0 && ctrl.plugins.isNotEmpty) ...[
                  YMAsyncButton(
                    label: _batchMode ? '完成批量' : '批量管理',
                    icon: _batchMode ? Icons.check_rounded : Icons.checklist_rounded,
                    focused: _batchMode,
                    height: 32,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    onPressed: () async {
                      setState(() {
                        _batchMode = !_batchMode;
                        if (!_batchMode) _selectedIds.clear();
                      });
                    },
                  ),
                  const SizedBox(width: 8),
                ],
                if (ctrl.subscriptions.isNotEmpty) ...[
                  YMAsyncButton(
                    label: ctrl.importingSource ? '同步中 ${ctrl.importingElapsedSec}s' : '刷新全部订阅',
                    icon: Icons.refresh_rounded,
                    loading: ctrl.importingSource,
                    height: 32,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    onPressed: ctrl.refreshAllSubscriptions,
                  ),
                  const SizedBox(width: 8),
                ],
                YMAsyncButton(
                  label: '粘贴安装',
                  icon: Icons.content_paste_rounded,
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  onPressed: () => _openAddPluginModal(initialTab: 1),
                ),
                if (activeMode == 2 || (ctrl.settings.enableMaccms && activeMode != 1)) ...[
                  const SizedBox(width: 8),
                  YMAsyncButton(
                    label: '添加采集站',
                    icon: Icons.dns_rounded,
                    height: 32,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    onPressed: () => _openAddPluginModal(initialTab: 2),
                  ),
                ],
              ],
            ),

            if (ctrl.importingSource) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: c.accentSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.accentLine),
                ),
                child: Row(
                  children: [
                    Icon(Icons.hourglass_top_rounded, size: 14, color: c.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        ctrl.importingElapsedSec >= 8
                            ? '${ctrl.importingStatusText}（${ctrl.importingElapsedSec}s · 正在等待远端响应）'
                            : '${ctrl.importingStatusText}（${ctrl.importingElapsedSec}s）',
                        style: TextStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),

            // 3. Active Mode Content (Virtualized)
            Expanded(
              child: switch (activeMode) {
                1 => _buildSubscriptionsMode(c, ctrl),
                2 => _buildMacCmsMode(c, ctrl),
                _ => _buildChannelWorkbenchMode(c, ctrl),
              },
            ),
          ],
        ),

        // Floating Bottom Batch Bar (Channel Workbench)
        if (_batchMode && activeMode == 0)
          Positioned(
            left: 0,
            right: 0,
            bottom: 8,
            child: Center(
              child: _buildBatchDockBar(c, ctrl),
            ),
          ),
      ],
    );
  }

  int _countActiveBuckets(List<InstalledPlugin> plugins) =>
      plugins.map((p) => _bucketKeyFor(p.type)).toSet().length;

  Widget _buildHealthCard(
    IdjColors c, {
    required String label,
    required String value,
    String suffix = '',
    required String sub,
    required Color dotColor,
    Color? valueColor,
    bool active = false,
    required VoidCallback onTap,
  }) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: active ? c.accentSoft : c.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: active ? c.accentLine : c.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 6),
                  Text(label, style: TextStyle(color: c.secondary, fontSize: 11.5, fontWeight: FontWeight.w600)),
                ],
              ),
              const SizedBox(height: 5),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    value,
                    style: TextStyle(
                      color: valueColor ?? c.text,
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      fontFamily: IdjFonts.mono,
                      fontFamilyFallback: IdjFonts.monoFallback,
                    ),
                  ),
                  if (suffix.isNotEmpty)
                    Text(
                      suffix,
                      style: TextStyle(
                        color: c.secondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        fontFamily: IdjFonts.mono,
                        fontFamilyFallback: IdjFonts.monoFallback,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 2),
              Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.tertiary, fontSize: 11)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildModePill(
    IdjColors c,
    String label, {
    required int count,
    required bool active,
    required VoidCallback onTap,
  }) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: active ? c.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: active ? c.onAccent : c.secondary,
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
              const SizedBox(width: 5),
              Text(
                '$count',
                style: TextStyle(
                  color: active ? c.onAccent.withValues(alpha: 0.82) : c.tertiary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  fontFamily: IdjFonts.mono,
                  fontFamilyFallback: IdjFonts.monoFallback,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFilterChip(
    IdjColors c, {
    required String label,
    required bool active,
    Color? accent,
    required VoidCallback onTap,
  }) {
    final tint = accent ?? c.accent;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: active ? tint.withValues(alpha: 0.18) : c.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? tint.withValues(alpha: 0.55) : c.hairline),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: active ? tint : c.secondary,
              fontSize: 12,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  List<InstalledPlugin> _filteredPlugins(AppController ctrl) {
    final q = _pluginSearch.trim().toLowerCase();
    return ctrl.plugins.where((p) {
      if (_pluginFilter == 'enabled' && !p.enabled) return false;
      if (_pluginFilter == 'disabled' && p.enabled) return false;
      if (_pluginFilter == 'broken' && (p.lastError ?? '').trim().isEmpty) return false;
      if (_pluginFilter == 'login' && !p.allowsLogin) return false;
      if (_pluginFilter == 'adult' && !p.adult) return false;
      if (q.isNotEmpty) {
        final hay = '${p.name} ${p.id} ${p.author} ${p.description} ${p.typeLabel}'.toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();
  }

  Widget _buildChannelWorkbenchMode(IdjColors c, AppController ctrl) {
    final filtered = _filteredPlugins(ctrl);
    final grouped = <String, List<InstalledPlugin>>{};
    for (final p in filtered) {
      grouped.putIfAbsent(_bucketKeyFor(p.type), () => []).add(p);
    }
    final activeBuckets = _bucketOrder.where((k) => (grouped[k]?.isNotEmpty ?? false)).toList();

    // Flatten headers & expanded rows into a single virtualized list for O(visible) rendering
    final rows = <_WorkbenchItem>[];
    for (final bk in activeBuckets) {
      final list = grouped[bk]!;
      final collapsed = _isBucketCollapsed(bk, list.length);
      rows.add(_WorkbenchItem.header(bucketKey: bk, plugins: list, collapsed: collapsed));
      if (!collapsed) {
        for (int i = 0; i < list.length; i++) {
          rows.add(_WorkbenchItem.plugin(
            bucketKey: bk,
            plugin: list[i],
            isFirst: i == 0,
            isLast: i == list.length - 1,
          ));
        }
      }
      rows.add(_WorkbenchItem.spacer());
    }

    final anyCollapsed = activeBuckets.any((k) => _isBucketCollapsed(k, grouped[k]!.length));
    final brokenCount = ctrl.plugins.where((p) => (p.lastError ?? '').trim().isNotEmpty).length;
    final loginCount = ctrl.plugins.where((p) => p.allowsLogin).length;
    final adultCount = ctrl.plugins.where((p) => p.adult).length;
    final disabledCount = ctrl.plugins.where((p) => !p.enabled).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Search + Filter Chips + Expand/Collapse Toolbar
        Row(
          children: [
            SizedBox(
              width: 280,
              height: 36,
              child: YMTextField(
                controller: _pluginSearchCtrl,
                placeholder: '搜索插件名、ID、作者或描述…',
                leadingIcon: Icons.search_rounded,
                onChanged: (v) => setState(() => _pluginSearch = v),
              ),
            ),
            if (_pluginSearch.isNotEmpty) ...[
              const SizedBox(width: 6),
              YMAsyncIconButton(
                icon: Icons.close_rounded,
                tooltip: '清空搜索',
                onPressed: () async {
                  _pluginSearchCtrl.clear();
                  setState(() => _pluginSearch = '');
                },
              ),
            ],
            const SizedBox(width: 10),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _buildFilterChip(c, label: '全部 ${ctrl.plugins.length}', active: _pluginFilter == 'all', onTap: () => setState(() => _pluginFilter = 'all')),
                    const SizedBox(width: 6),
                    _buildFilterChip(c, label: '已启用', active: _pluginFilter == 'enabled', accent: c.ok, onTap: () => setState(() => _pluginFilter = 'enabled')),
                    if (disabledCount > 0) ...[
                      const SizedBox(width: 6),
                      _buildFilterChip(c, label: '已停用 $disabledCount', active: _pluginFilter == 'disabled', onTap: () => setState(() => _pluginFilter = 'disabled')),
                    ],
                    if (brokenCount > 0) ...[
                      const SizedBox(width: 6),
                      _buildFilterChip(c, label: '异常 $brokenCount', active: _pluginFilter == 'broken', accent: c.danger, onTap: () => setState(() => _pluginFilter = 'broken')),
                    ],
                    if (loginCount > 0) ...[
                      const SizedBox(width: 6),
                      _buildFilterChip(c, label: '需登录 $loginCount', active: _pluginFilter == 'login', onTap: () => setState(() => _pluginFilter = 'login')),
                    ],
                    if (adultCount > 0) ...[
                      const SizedBox(width: 6),
                      _buildFilterChip(c, label: '18+ $adultCount', active: _pluginFilter == 'adult', accent: c.danger, onTap: () => setState(() => _pluginFilter = 'adult')),
                    ],
                  ],
                ),
              ),
            ),
            if (activeBuckets.isNotEmpty && _pluginSearch.trim().isEmpty && _pluginFilter == 'all') ...[
              const SizedBox(width: 8),
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () {
                    setState(() {
                      if (anyCollapsed) {
                        _collapsedBuckets.clear();
                        _autoCollapsedBuckets.addAll(activeBuckets);
                      } else {
                        _collapsedBuckets.addAll(activeBuckets);
                        _autoCollapsedBuckets.addAll(activeBuckets);
                      }
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.hairline),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(anyCollapsed ? Icons.unfold_more_rounded : Icons.unfold_less_rounded, size: 14, color: c.secondary),
                        const SizedBox(width: 4),
                        Text(anyCollapsed ? '全部展开' : '全部收起', style: TextStyle(color: c.secondary, fontSize: 12, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),

        // Virtualized Channel Buckets & Plugin Rows
        Expanded(
          child: ctrl.plugins.isEmpty
              ? _buildEmptyCard(
                  c,
                  icon: Icons.extension_rounded,
                  title: '当前为零内置空壳状态',
                  subtitle: '点击右上角「添加插件 / 订阅」，或直接将 .idjplugin / .idjbackup 文件拖入窗口即可安装。',
                  actionLabel: '添加链接 / 订阅',
                  onAction: () => _openAddPluginModal(initialTab: 0),
                )
              : rows.isEmpty
                  ? _buildEmptyCard(
                      c,
                      icon: Icons.filter_list_off_rounded,
                      title: '没有匹配的插件',
                      subtitle: '尝试更换关键词或清除当前筛选条件。',
                      actionLabel: '重置筛选',
                      onAction: () async {
                        _pluginSearchCtrl.clear();
                        setState(() {
                          _pluginSearch = '';
                          _pluginFilter = 'all';
                        });
                      },
                    )
                  : ListView.builder(
                      padding: EdgeInsets.only(bottom: _batchMode ? 96 : 64),
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final item = rows[index];
                        if (item.isSpacer) return const SizedBox(height: 10);
                        if (item.isHeader) {
                          return _buildBucketHeader(
                            c,
                            ctrl,
                            bucketKey: item.bucketKey!,
                            plugins: item.bucketPlugins!,
                            collapsed: item.collapsed,
                          );
                        }
                        return IdjReorderMotionItem(
                          key: ValueKey('pwb_${item.plugin!.id}'),
                          index: index,
                          child: _buildWorkbenchPluginRow(
                            c,
                            ctrl,
                            item.plugin!,
                            isLast: item.isLast,
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  Widget _buildBucketHeader(
    IdjColors c,
    AppController ctrl, {
    required String bucketKey,
    required List<InstalledPlugin> plugins,
    required bool collapsed,
  }) {
    final (label, icon, tint) = _bucketMeta(c, bucketKey);
    final enabledCount = plugins.where((p) => p.enabled).length;
    final brokenCount = plugins.where((p) => (p.lastError ?? '').trim().isNotEmpty).length;
    final allEnabled = enabledCount == plugins.length;
    final ids = plugins.map((p) => p.id).toList();
    final selectedInBucket = ids.where(_selectedIds.contains).length;

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: collapsed
            ? BorderRadius.circular(14)
            : const BorderRadius.vertical(top: Radius.circular(14)),
        border: Border.all(color: c.hairline),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: collapsed
              ? BorderRadius.circular(14)
              : const BorderRadius.vertical(top: Radius.circular(14)),
          onTap: () {
            if (_pluginSearch.trim().isNotEmpty || _pluginFilter != 'all') return;
            setState(() {
              _autoCollapsedBuckets.add(bucketKey);
              if (collapsed) {
                _collapsedBuckets.remove(bucketKey);
              } else {
                _collapsedBuckets.add(bucketKey);
              }
            });
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Icon(
                  collapsed ? Icons.chevron_right_rounded : Icons.expand_more_rounded,
                  size: 18,
                  color: c.secondary,
                ),
                const SizedBox(width: 6),
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: tint.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, size: 15, color: tint),
                ),
                const SizedBox(width: 10),
                Text(label, style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w800)),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: c.elevated,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$enabledCount / ${plugins.length}',
                    style: TextStyle(
                      color: c.secondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      fontFamily: IdjFonts.mono,
                      fontFamilyFallback: IdjFonts.monoFallback,
                    ),
                  ),
                ),
                if (brokenCount > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: c.danger.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '$brokenCount 异常',
                      style: TextStyle(color: c.danger, fontSize: 10.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
                const Spacer(),
                if (_batchMode)
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () {
                      setState(() {
                        if (selectedInBucket == ids.length) {
                          _selectedIds.removeAll(ids);
                        } else {
                          _selectedIds.addAll(ids);
                        }
                      });
                    },
                    child: Text(
                      selectedInBucket == ids.length ? '取消本组' : '全选本组',
                      style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  )
                else
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: () => ctrl.togglePluginsBatch(ids, !allEnabled),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: allEnabled ? c.elevated : tint.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: allEnabled ? c.hairline : tint.withValues(alpha: 0.45)),
                        ),
                        child: Text(
                          allEnabled ? '全停' : '全开',
                          style: TextStyle(
                            color: allEnabled ? c.secondary : tint,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWorkbenchPluginRow(
    IdjColors c,
    AppController ctrl,
    InstalledPlugin pl, {
    required bool isLast,
  }) {
    final hiddenByAdult = pl.adult && !ctrl.settings.showAdult;
    final hasError = (pl.lastError ?? '').trim().isNotEmpty;
    final prof = ctrl.accountProfiles[pl.id];
    final selected = _selectedIds.contains(pl.id);
    final dotColor = hasError
        ? c.danger
        : (pl.enabled && !hiddenByAdult ? c.ok : c.tertiary);

    return Container(
      decoration: BoxDecoration(
        color: selected ? c.accentSoft : c.surface.withValues(alpha: 0.65),
        borderRadius: isLast ? const BorderRadius.vertical(bottom: Radius.circular(14)) : BorderRadius.zero,
        border: Border(
          left: BorderSide(color: c.hairline),
          right: BorderSide(color: c.hairline),
          bottom: BorderSide(color: c.hairline),
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: isLast ? const BorderRadius.vertical(bottom: Radius.circular(14)) : BorderRadius.zero,
          onTap: () async {
            if (_batchMode) {
              setState(() {
                if (selected) {
                  _selectedIds.remove(pl.id);
                } else {
                  _selectedIds.add(pl.id);
                }
              });
              return;
            }
            await showDialog(
              context: context,
              builder: (_) => PluginConfigDialog(ctrl: ctrl, pluginId: pl.id),
            );
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                if (_batchMode) ...[
                  Icon(
                    selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                    size: 19,
                    color: selected ? c.accent : c.tertiary,
                  ),
                  const SizedBox(width: 12),
                ] else ...[
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              pl.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: pl.enabled ? c.text : c.secondary,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'v${pl.version}',
                            style: IdjFonts.monoStyle(color: c.tertiary, fontSize: 11),
                          ),
                          if (pl.lastLatencyMs != null) ...[
                            const SizedBox(width: 6),
                            Text(
                              '${pl.lastLatencyMs}ms',
                              style: IdjFonts.monoStyle(
                                color: pl.lastLatencyMs! > 2500 ? c.accentWarm : c.ok,
                                fontSize: 11,
                              ),
                            ),
                          ],
                          if (prof != null) ...[
                            const SizedBox(width: 6),
                            _buildMiniTag(c, '已登录 · ${prof.nickname}', color: c.ok),
                          ] else if (pl.allowsLogin) ...[
                            const SizedBox(width: 6),
                            _buildMiniTag(c, '需登录', color: c.secondary),
                          ],
                          if (hasError) ...[
                            const SizedBox(width: 6),
                            _buildMiniTag(c, '异常', color: c.danger),
                          ],
                          if (pl.adult) ...[
                            const SizedBox(width: 6),
                            _buildMiniTag(c, hiddenByAdult ? '18+ 已隐藏' : '18+', color: c.danger),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        hasError
                            ? '错误：${pl.lastError}'
                            : (pl.description.isNotEmpty ? '${pl.id}  ·  ${pl.description}' : pl.id),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: hasError ? c.danger : c.tertiary,
                          fontSize: 11.5,
                          fontFamily: hasError ? null : IdjFonts.mono,
                          fontFamilyFallback: hasError ? null : IdjFonts.monoFallback,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!_batchMode) ...[
                  const SizedBox(width: 8),
                  YMAsyncIconButton(
                    icon: Icons.play_arrow_rounded,
                    tooltip: '运行自检测试',
                    onPressed: () => ctrl.testPlugin(pl.id),
                  ),
                  const SizedBox(width: 6),
                  YMToggleSwitch(
                    value: pl.enabled,
                    onChanged: (v) => ctrl.togglePlugin(pl.id, v),
                  ),
                  const SizedBox(width: 4),
                  PopupMenuButton<String>(
                    tooltip: '更多操作',
                    color: c.surface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: c.hairline),
                    ),
                    icon: Icon(Icons.more_horiz_rounded, color: c.secondary, size: 19),
                    onSelected: (action) async {
                      switch (action) {
                        case 'config':
                          await showDialog(
                            context: context,
                            builder: (_) => PluginConfigDialog(ctrl: ctrl, pluginId: pl.id),
                          );
                        case 'test':
                          await ctrl.testPlugin(pl.id);
                        case 'logs':
                          setState(() {
                            _selectedLogPluginId = pl.id;
                            _subTab = 2;
                          });
                          await ctrl.refreshLogs();
                        case 'clear':
                          await ctrl.clearPluginData(pl.id);
                        case 'remove':
                          final ok = await _confirmDangerDialog(
                            c: c,
                            title: '卸载「${pl.name}」？',
                            message: '卸载后将移除该插件包及其本地沙箱数据，随时可从订阅或本地文件重新安装。',
                          );
                          if (ok) await ctrl.removePlugin(pl.id);
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'config',
                        child: Row(children: [
                          Icon(Icons.tune_rounded, size: 16, color: c.text),
                          const SizedBox(width: 8),
                          Text('配置参数与域名', style: TextStyle(color: c.text, fontSize: 13)),
                        ]),
                      ),
                      PopupMenuItem(
                        value: 'test',
                        child: Row(children: [
                          Icon(Icons.play_arrow_rounded, size: 16, color: c.accent),
                          const SizedBox(width: 8),
                          Text('运行自检测试', style: TextStyle(color: c.text, fontSize: 13)),
                        ]),
                      ),
                      PopupMenuItem(
                        value: 'logs',
                        child: Row(children: [
                          Icon(Icons.terminal_rounded, size: 16, color: c.secondary),
                          const SizedBox(width: 8),
                          Text('查看运行日志', style: TextStyle(color: c.text, fontSize: 13)),
                        ]),
                      ),
                      PopupMenuItem(
                        value: 'clear',
                        child: Row(children: [
                          Icon(Icons.cleaning_services_rounded, size: 16, color: c.secondary),
                          const SizedBox(width: 8),
                          Text('清空缓存与登录态', style: TextStyle(color: c.text, fontSize: 13)),
                        ]),
                      ),
                      const PopupMenuDivider(),
                      PopupMenuItem(
                        value: 'remove',
                        child: Row(children: [
                          Icon(Icons.delete_outline_rounded, size: 16, color: c.danger),
                          const SizedBox(width: 8),
                          Text('卸载插件', style: TextStyle(color: c.danger, fontSize: 13, fontWeight: FontWeight.w700)),
                        ]),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMiniTag(IdjColors c, String text, {required Color color}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(text, style: TextStyle(color: color, fontSize: 10.5, fontWeight: FontWeight.w700)),
    );
  }

  Widget _buildBatchDockBar(IdjColors c, AppController ctrl) {
    final filteredIds = _filteredPlugins(ctrl).map((e) => e.id).toSet();
    final allFilteredSelected = filteredIds.isNotEmpty && filteredIds.every(_selectedIds.contains);
    final count = _selectedIds.length;

    return YMDockSurface(
      radius: 999,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '已选 $count 个',
            style: TextStyle(
              color: c.text,
              fontSize: 13,
              fontWeight: FontWeight.w800,
              fontFamily: IdjFonts.mono,
              fontFamilyFallback: IdjFonts.monoFallback,
            ),
          ),
          const SizedBox(width: 10),
          YMAsyncButton(
            label: allFilteredSelected ? '取消全选' : '全选当前 (${filteredIds.length})',
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            onPressed: () async {
              setState(() {
                if (allFilteredSelected) {
                  _selectedIds.removeAll(filteredIds);
                } else {
                  _selectedIds.addAll(filteredIds);
                }
              });
            },
          ),
          const SizedBox(width: 8),
          YMAsyncButton(
            label: '批量启用',
            focused: count > 0,
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            onPressed: count == 0
                ? null
                : () async {
                    final ids = Set<String>.from(_selectedIds);
                    await ctrl.togglePluginsBatch(ids, true);
                    if (mounted) setState(() => _selectedIds.clear());
                  },
          ),
          const SizedBox(width: 6),
          YMAsyncButton(
            label: '批量停用',
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            onPressed: count == 0
                ? null
                : () async {
                    final ids = Set<String>.from(_selectedIds);
                    await ctrl.togglePluginsBatch(ids, false);
                    if (mounted) setState(() => _selectedIds.clear());
                  },
          ),
          const SizedBox(width: 6),
          MouseRegion(
            cursor: count > 0 ? SystemMouseCursors.click : SystemMouseCursors.basic,
            child: GestureDetector(
              onTap: count == 0
                  ? null
                  : () async {
                      final ids = Set<String>.from(_selectedIds);
                      final ok = await _confirmDangerDialog(
                        c: c,
                        title: '批量卸载 ${ids.length} 个插件？',
                        message: '此操作会移除所选插件包及其本地缓存/登录态，可随时重新安装。',
                      );
                      if (!ok) return;
                      await ctrl.removePluginsBatch(ids);
                      if (mounted) {
                        setState(() {
                          _selectedIds.clear();
                          _batchMode = false;
                        });
                      }
                    },
              child: Container(
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: count > 0 ? c.danger.withValues(alpha: 0.16) : c.elevated,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: count > 0 ? c.danger.withValues(alpha: 0.5) : c.hairline),
                ),
                child: Text(
                  '批量卸载',
                  style: TextStyle(
                    color: count > 0 ? c.danger : c.tertiary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSubscriptionsMode(IdjColors c, AppController ctrl) {
    final q = _subSearch.trim().toLowerCase();
    final filtered = ctrl.subscriptions.where((s) {
      if (q.isEmpty) return true;
      return '${s.name} ${s.url}'.toLowerCase().contains(q);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox(
              width: 300,
              height: 36,
              child: YMTextField(
                controller: _subSearchCtrl,
                placeholder: '搜索订阅名称或 URL…',
                leadingIcon: Icons.search_rounded,
                onChanged: (v) => setState(() => _subSearch = v),
              ),
            ),
            if (_subSearch.isNotEmpty) ...[
              const SizedBox(width: 6),
              YMAsyncIconButton(
                icon: Icons.close_rounded,
                tooltip: '清空搜索',
                onPressed: () async {
                  _subSearchCtrl.clear();
                  setState(() => _subSearch = '');
                },
              ),
            ],
            const Spacer(),
            Text(
              '共 ${filtered.length} 个订阅 · 刷新会自动同步并更新对应插件包',
              style: TextStyle(color: c.tertiary, fontSize: 12),
            ),
            const SizedBox(width: 10),
            YMAsyncButton(
              label: '添加订阅',
              icon: Icons.add_rounded,
              filled: true,
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              onPressed: () => _openAddPluginModal(initialTab: 0),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: ctrl.subscriptions.isEmpty
              ? _buildEmptyCard(
                  c,
                  icon: Icons.rss_feed_rounded,
                  title: '还没有添加任何插件订阅源',
                  subtitle: '添加一个 HTTPS 订阅链接（subscription.json），即可统一拉取和检查多个插件的更新。',
                  actionLabel: '添加订阅地址',
                  onAction: () => _openAddPluginModal(initialTab: 0),
                )
              : filtered.isEmpty
                  ? _buildEmptyCard(
                      c,
                      icon: Icons.search_off_rounded,
                      title: '没有匹配的订阅源',
                      subtitle: '请更换搜索关键词。',
                      actionLabel: '清空搜索',
                      onAction: () async {
                        _subSearchCtrl.clear();
                        setState(() => _subSearch = '');
                      },
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.only(bottom: 72),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final sub = filtered[index];
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          decoration: BoxDecoration(
                            color: c.surface,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: c.hairline),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: c.accentSoft,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Icon(Icons.rss_feed_rounded, color: c.accent, size: 18),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            sub.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w800),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        _buildMiniTag(c, '${sub.pluginCount} 插件', color: c.accent),
                                        if (sub.cmsCount > 0) ...[
                                          const SizedBox(width: 6),
                                          _buildMiniTag(c, '${sub.cmsCount} 采集站', color: c.accentWarm),
                                        ],
                                        const SizedBox(width: 8),
                                        Text(
                                          '更新于 ${_formatRelativeTime(sub.updatedAtMs)}',
                                          style: TextStyle(color: c.tertiary, fontSize: 11),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      sub.url,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: IdjFonts.monoStyle(color: c.secondary, fontSize: 11.5),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              YMAsyncButton(
                                label: '同步',
                                icon: Icons.refresh_rounded,
                                height: 30,
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                                onPressed: () => ctrl.refreshSubscription(sub.url),
                              ),
                              const SizedBox(width: 6),
                              YMAsyncIconButton(
                                icon: Icons.delete_outline_rounded,
                                tooltip: '移除订阅记录',
                                onPressed: () async {
                                  final ok = await _confirmDangerDialog(
                                    c: c,
                                    title: '移除订阅「${sub.name}」？',
                                    message: '仅删除该订阅记录，已安装的插件会保留在频道工作台中。',
                                    confirmLabel: '确认移除',
                                  );
                                  if (ok) await ctrl.removeSubscription(sub.url);
                                },
                              ),
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  Widget _buildMacCmsMode(IdjColors c, AppController ctrl) {
    final q = _cmsSearch.trim().toLowerCase();
    final filtered = ctrl.maccmsSites.where((s) {
      if (_cmsFilter == 'enabled' && !s.enabled) return false;
      if (_cmsFilter == 'disabled' && s.enabled) return false;
      if (_cmsFilter == 'adult' && !s.adult) return false;
      if (q.isNotEmpty) {
        if (!'${s.name} ${s.api}'.toLowerCase().contains(q)) return false;
      }
      return true;
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox(
              width: 280,
              height: 36,
              child: YMTextField(
                controller: _cmsSearchCtrl,
                placeholder: '搜索采集站名称或接口地址…',
                leadingIcon: Icons.search_rounded,
                onChanged: (v) => setState(() => _cmsSearch = v),
              ),
            ),
            const SizedBox(width: 10),
            _buildFilterChip(c, label: '全部 ${ctrl.maccmsSites.length}', active: _cmsFilter == 'all', onTap: () => setState(() => _cmsFilter = 'all')),
            const SizedBox(width: 6),
            _buildFilterChip(c, label: '已启用', active: _cmsFilter == 'enabled', accent: c.ok, onTap: () => setState(() => _cmsFilter = 'enabled')),
            const SizedBox(width: 6),
            _buildFilterChip(c, label: '已停用', active: _cmsFilter == 'disabled', onTap: () => setState(() => _cmsFilter = 'disabled')),
            if (ctrl.maccmsSites.any((s) => s.adult)) ...[
              const SizedBox(width: 6),
              _buildFilterChip(c, label: '18+', active: _cmsFilter == 'adult', accent: c.danger, onTap: () => setState(() => _cmsFilter = 'adult')),
            ],
            const Spacer(),
            YMAsyncButton(
              label: ctrl.testingSourceSpeed ? '测速中…' : '一键测速',
              icon: Icons.bolt_rounded,
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 11),
              onPressed: ctrl.testingSourceSpeed ? null : ctrl.runSourcesSpeedTest,
            ),
            if (ctrl.deadTestedSourceCount > 0) ...[
              const SizedBox(width: 6),
              YMAsyncButton(
                label: '停用失效 (${ctrl.deadTestedSourceCount})',
                icon: Icons.cleaning_services_rounded,
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                onPressed: ctrl.disableDeadTestedSources,
              ),
            ],
            const SizedBox(width: 8),
            YMAsyncButton(
              label: '添加采集站',
              icon: Icons.add_rounded,
              filled: true,
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              onPressed: () => _openAddPluginModal(initialTab: 2),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: ctrl.maccmsSites.isEmpty
              ? _buildEmptyCard(
                  c,
                  icon: Icons.dns_rounded,
                  title: '暂未添加苹果 CMS 采集站',
                  subtitle: '点击右上角「添加采集站」填入公开 HTTPS 采集接口（?ac=list / ?ac=detail）即可聚合检索。',
                  actionLabel: '添加采集站',
                  onAction: () => _openAddPluginModal(initialTab: 2),
                )
              : filtered.isEmpty
                  ? _buildEmptyCard(
                      c,
                      icon: Icons.filter_list_off_rounded,
                      title: '没有匹配的采集站',
                      subtitle: '请更换搜索关键词或重置筛选。',
                      actionLabel: '重置筛选',
                      onAction: () async {
                        _cmsSearchCtrl.clear();
                        setState(() {
                          _cmsSearch = '';
                          _cmsFilter = 'all';
                        });
                      },
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.only(bottom: 72),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final site = filtered[index];
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                          decoration: BoxDecoration(
                            color: c.surface,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: c.hairline),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: site.enabled ? c.ok : c.tertiary,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Text(site.name, style: TextStyle(color: c.text, fontSize: 13.5, fontWeight: FontWeight.w700)),
                                        const SizedBox(width: 8),
                                        _buildMiniTag(c, 'MacCMS', color: c.secondary),
                                        if (site.adult) ...[
                                          const SizedBox(width: 6),
                                          _buildMiniTag(c, '18+', color: c.danger),
                                        ],
                                        if (ctrl.sourceLatencyMs.containsKey(site.key)) ...[
                                          const SizedBox(width: 6),
                                          _buildMiniTag(
                                            c,
                                            ctrl.sourceLatencyMs[site.key]! > 0 ? '${ctrl.sourceLatencyMs[site.key]}ms' : '失效',
                                            color: ctrl.sourceLatencyMs[site.key]! > 0 ? c.ok : c.danger,
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      site.api,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: IdjFonts.monoStyle(color: c.secondary, fontSize: 11.5),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              YMToggleSwitch(
                                value: site.enabled,
                                onChanged: (v) => ctrl.toggleMacCmsSite(site.key, v),
                              ),
                              const SizedBox(width: 6),
                              YMAsyncIconButton(
                                icon: Icons.delete_outline_rounded,
                                tooltip: '移除采集站',
                                onPressed: () => ctrl.removeMacCmsSite(site.key),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  Widget _buildEmptyCard(
    IdjColors c, {
    required IconData icon,
    required String title,
    required String subtitle,
    required String actionLabel,
    required Future<void> Function() onAction,
  }) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 440),
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 28),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: c.hairline),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(12)),
              child: Icon(icon, color: c.accent, size: 22),
            ),
            const SizedBox(height: 12),
            Text(title, style: TextStyle(color: c.text, fontSize: 15, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text(subtitle, textAlign: TextAlign.center, style: TextStyle(color: c.secondary, fontSize: 12.5, height: 1.5)),
            const SizedBox(height: 16),
            YMAsyncButton(label: actionLabel, filled: true, height: 34, onPressed: onAction),
          ],
        ),
      ),
    );
  }

  // ==================== 2. 运行日志 (Live Rust Sandbox Console) ====================

  Widget _buildLogsConsole(IdjColors c, AppController ctrl) {
    final selectedId = _selectedLogPluginId ?? ctrl.plugins.firstOrNull?.id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        YMDoodleSectionHeader(
          title: '本地沙箱与代理日志',
          note: '127.0.0.1:${ctrl.core?.proxyPort ?? 0}',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              YMAsyncButton(
                label: '刷新',
                loadingLabel: '刷新中…',
                height: 32,
                onPressed: () => ctrl.refreshLogs(),
              ),
              const SizedBox(width: 8),
              YMAsyncButton(
                label: '清空',
                loadingLabel: '清空中…',
                height: 32,
                onPressed: () async {
                  await ctrl.core?.invoke('logs.clear');
                  await ctrl.refreshLogs();
                  ctrl.showToast('已清空运行日志');
                },
              ),
              if (selectedId != null) ...[
                const SizedBox(width: 8),
                YMAsyncButton(
                  label: '测试解析',
                  loadingLabel: '测试中…',
                  filled: true,
                  height: 32,
                  onPressed: () => ctrl.testPlugin(selectedId),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: YMDockSurface(
            radius: 16,
            padding: const EdgeInsets.all(14),
            child: ctrl.logs.isEmpty
                ? Center(child: Text('暂无沙箱运行日志', style: TextStyle(color: c.tertiary, fontSize: 13)))
                : ListView.builder(
                    itemCount: ctrl.logs.length,
                    itemBuilder: (_, i) {
                      final entry = ctrl.logs[i];
                      final lvlColor = switch (entry.level) {
                        'OK' => c.accent,
                        'ERR' => c.danger,
                        'WARN' => c.accentWarm,
                        _ => c.secondary,
                      };
                      final dt = DateTime.fromMillisecondsSinceEpoch(entry.tsMs);
                      final ts =
                          '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}';
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: SelectableText.rich(
                          TextSpan(
                            style: TextStyle(color: c.text, fontSize: 12.2, fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback, height: 1.45),
                            children: [
                              TextSpan(text: '$ts ', style: TextStyle(color: c.tertiary)),
                              TextSpan(text: '[${entry.level}] ', style: TextStyle(color: lvlColor, fontWeight: FontWeight.w700)),
                              TextSpan(text: '(${entry.scope}) ', style: TextStyle(color: c.secondary)),
                              TextSpan(text: entry.message),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  // ==================== 3. 设置与同步 (Adult Toggle + Modules + Kernel + WebDAV) ====================

  Widget _buildSettingsAndSync(IdjColors c, AppController ctrl) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(right: 24, bottom: 92),
            children: [
              const YMDoodleSectionHeader(title: '内容与可选模块'),
              const SizedBox(height: 10),
              _SettingSwitchRow(
                title: '显示成人内容（18+ 片源）',
                subtitle: '开启后显示已安装的 adult 插件（如黄果短剧），请确认您已满 18 周岁',
                value: ctrl.settings.showAdult,
                onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(showAdult: v)),
              ),
              _SettingSwitchRow(
                title: '启用 TVBox / 直播标签',
                subtitle: '默认关闭，开启后在左侧导航栏显示 TVBox 直播与采集站入口',
                value: ctrl.settings.enableTvbox,
                onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(enableTvbox: v)),
              ),
              _SettingSwitchRow(
                title: '启用 MacCMS 采集站',
                subtitle: '支持用户手动添加公开 HTTPS 采集接口并参与全局聚合搜索',
                value: ctrl.settings.enableMaccms,
                onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(enableMaccms: v)),
              ),
              const SizedBox(height: 24),
              const YMDoodleSectionHeader(title: '全局播放偏好与弹幕默认设置'),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline))),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('默认视频播放倍速', style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w600)),
                        Text(
                          '${ctrl.settings.defaultPlaybackSpeed.toStringAsFixed(ctrl.settings.defaultPlaybackSpeed % 1 == 0 ? 1 : 2)}×',
                          style: IdjFonts.monoStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text('打开任意剧集或短剧时自动生效，不再需要每次手动调倍速',
                        style: TextStyle(color: c.secondary, fontSize: 12)),
                    const SizedBox(height: 10),
                    Builder(builder: (_) {
                      const speeds = [0.75, 1.0, 1.25, 1.5, 2.0];
                      int bestIdx = 1;
                      double bestDiff = 99;
                      for (int i = 0; i < speeds.length; i++) {
                        final diff = (speeds[i] - ctrl.settings.defaultPlaybackSpeed).abs();
                        if (diff < bestDiff) {
                          bestDiff = diff;
                          bestIdx = i;
                        }
                      }
                      return YMSegmentedTabs(
                        labels: const ['0.75×', '1.0×', '1.25×', '1.5×', '2.0×'],
                        selectedIndex: bestIdx,
                        onChanged: (i) => ctrl.setPlaybackSpeed(speeds[i], persistDefault: true),
                      );
                    }),
                  ],
                ),
              ),
              _SettingSwitchRow(
                title: '自动连播下一集',
                subtitle: '当前剧集播放完成后自动无缝切换至下一集',
                value: ctrl.settings.autoNextEpisode,
                onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(autoNextEpisode: v)),
              ),
              _SettingSwitchRow(
                title: '硬件加速解码',
                subtitle: 'libmpv GPU 零拷贝纹理直出（macOS VideoToolbox / Windows D3D11）',
                value: ctrl.settings.hardwareDecode,
                onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(hardwareDecode: v)),
              ),
              _SettingSwitchRow(
                title: 'HDR 色调映射',
                subtitle: '自动适配 SDR / XDR 桌面显示器，杜绝灰片与过曝',
                value: ctrl.settings.hdrToneMapping,
                onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(hdrToneMapping: v)),
              ),
              _SettingSwitchRow(
                title: '默认开启弹幕',
                subtitle: '顶部防碰撞固定轨道渲染，支持红果官方弹幕流与小窗自适应',
                value: ctrl.settings.danmakuEnabled,
                onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(danmakuEnabled: v)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline))),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('默认弹幕显示区域', style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w600)),
                        Text(
                          '${(ctrl.settings.danmakuTopRatio * 100).round()}% 屏幕顶部',
                          style: IdjFonts.monoStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Builder(builder: (_) {
                      const ratios = [0.24, 0.34, 0.50, 0.72];
                      int bestIdx = 0;
                      double bestDiff = 99;
                      for (int i = 0; i < ratios.length; i++) {
                        final d = (ratios[i] - ctrl.settings.danmakuTopRatio).abs();
                        if (d < bestDiff) {
                          bestDiff = d;
                          bestIdx = i;
                        }
                      }
                      return YMSegmentedTabs(
                        labels: const ['1/4 屏', '1/3 屏', '半屏', '3/4 屏'],
                        selectedIndex: bestIdx,
                        onChanged: (i) => ctrl.updateSettings(ctrl.settings.copyWith(danmakuTopRatio: ratios[i])),
                      );
                    }),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('默认弹幕不透明度', style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w600)),
                        Text(
                          '${(ctrl.settings.danmakuOpacity * 100).round()}%',
                          style: IdjFonts.monoStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                    Slider(
                      value: ctrl.settings.danmakuOpacity.clamp(0.25, 1.0),
                      min: 0.25,
                      max: 1.0,
                      divisions: 15,
                      activeColor: c.accent,
                      onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(danmakuOpacity: v)),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline))),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('默认音乐音效 (EQ)', style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w600)),
                        Text(
                          musicEqLabel(ctrl.settings.musicEqPreset),
                          style: IdjFonts.monoStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: kMusicEqPresets.map((p) {
                        final on = ctrl.settings.musicEqPreset == p.id;
                        return YMControlSurface(
                          radius: 999,
                          height: 30,
                          focused: on,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          tooltip: p.desc,
                          onTap: () => ctrl.setMusicEqPreset(p.id),
                          child: Center(
                            widthFactor: 1.0,
                            child: Text(
                              p.label,
                              style: TextStyle(
                                color: on ? c.accent : c.secondary,
                                fontSize: 12,
                                fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline))),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('短剧切集预缓冲（Win / Mac 通用）',
                                  style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w600)),
                              const SizedBox(height: 2),
                              Text('后台提前解析并预载后续剧集视频流，切集时秒开不转圈',
                                  style: TextStyle(color: c.secondary, fontSize: 12)),
                            ],
                          ),
                        ),
                        YMAsyncButton(
                          label: '清缓存',
                          loadingLabel: '清理中…',
                          height: 28,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          onPressed: () async {
                            await ctrl.core?.invoke('proxy.clear_cache');
                            ctrl.prebufferedEpisodeKeys.clear();
                            ctrl.showToast('已清空内存预缓冲缓存');
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    YMSegmentedTabs(
                      labels: const ['关闭', '预载 1 集', '预载 2 集', '预载 3 集'],
                      selectedIndex: ctrl.settings.prebufferEpisodes.clamp(0, 3),
                      onChanged: (i) => ctrl.updateSettings(ctrl.settings.copyWith(prebufferEpisodes: i)),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline))),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('PC 默认弹幕字号', style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w600)),
                        Text(
                          '${ctrl.settings.danmakuFontSize.round()} px',
                          style: IdjFonts.monoStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                    Slider(
                      value: ctrl.settings.danmakuFontSize.clamp(14.0, 30.0),
                      min: 14.0,
                      max: 30.0,
                      divisions: 16,
                      activeColor: c.accent,
                      onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(danmakuFontSize: v)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              const YMDoodleSectionHeader(title: '字体、窗口托盘与引导'),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline))),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('界面固定字体', style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text('内置开源思源黑体 + JetBrains Mono，彻底替代 Windows 默认丑字体',
                        style: TextStyle(color: c.secondary, fontSize: 12)),
                    const SizedBox(height: 10),
                    YMSegmentedTabs(
                      labels: const ['内置思源黑体（推荐）', '系统原生字体'],
                      selectedIndex: ctrl.settings.fontPreset == 'system' ? 1 : 0,
                      onChanged: (i) => ctrl.updateSettings(
                        ctrl.settings.copyWith(fontPreset: i == 1 ? 'system' : 'bundled'),
                      ),
                    ),
                  ],
                ),
              ),
              _SettingSwitchRow(
                title: Platform.isMacOS ? '点击关闭按钮时隐藏到顶部菜单栏' : '点击关闭按钮时最小化到系统托盘',
                subtitle: Platform.isMacOS
                    ? '开启后点左上角关闭将隐藏到菜单栏后台运行（点程序坞图标或菜单栏可恢复）；关闭时直接退出'
                    : '开启后点右上角 × 将隐藏到托盘后台运行；关闭时点 × 直接彻底退出',
                value: ctrl.settings.closeToTray,
                onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(closeToTray: v)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline))),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('顶部片源栏排序与隐藏', style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 2),
                          Text(
                            '当前首页显示 ${ctrl.videoSources.length} 个 · 已收起 ${(ctrl.allVideoSources.length - ctrl.videoSources.length).clamp(0, 999)} 个',
                            style: TextStyle(color: c.secondary, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    YMControlSurface(
                      radius: 999,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                      onTap: () => ctrl.setSourceManageOpen(true),
                      child: Text('去管理', style: TextStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w700)),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('初次使用新手引导', style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 2),
                          Text('随时重新查看导入教程、滚轮横滑、小窗置顶与托盘操作提示',
                              style: TextStyle(color: c.secondary, fontSize: 12)),
                        ],
                      ),
                    ),
                    YMControlSurface(
                      radius: 999,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                      onTap: ctrl.reopenOnboarding,
                      child: Text('重新查看', style: TextStyle(color: c.text, fontSize: 12.5, fontWeight: FontWeight.w600)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(left: 12, bottom: 92),
            children: [
              const YMDoodleSectionHeader(title: '跨端备份（兼容 iOS / Android）'),
              const SizedBox(height: 12),
              Text(
                '与手机端 100% 互通 .idjbackup 格式，双向合并观看进度、收藏与插件，并原样保留移动端小说等独立字段绝不覆盖。',
                style: TextStyle(color: c.secondary, fontSize: 13, height: 1.6),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  YMAsyncButton(
                    label: '导入 .idjbackup',
                    loadingLabel: '导入中…',
                    icon: Icons.file_download_outlined,
                    radius: 12,
                    height: 38,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    onPressed: _importBackup,
                  ),
                  const SizedBox(width: 10),
                  YMAsyncButton(
                    label: '导出 .idjbackup',
                    loadingLabel: '导出中…',
                    icon: Icons.file_upload_outlined,
                    radius: 12,
                    height: 38,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    onPressed: _exportBackup,
                  ),
                ],
              ),
              const SizedBox(height: 26),
              const YMDoodleSectionHeader(title: 'WebDAV 双向同步'),
              const SizedBox(height: 12),
              YMTextField(controller: _wdUrlCtrl, placeholder: 'WebDAV 服务器地址 (https://...)', mono: true),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: YMTextField(controller: _wdUserCtrl, placeholder: '账号')),
                  const SizedBox(width: 10),
                  Expanded(child: YMTextField(controller: _wdPassCtrl, placeholder: '密码 / 应用密钥', obscureText: true)),
                ],
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: YMAsyncButton(
                  label: '立即双向同步',
                  loadingLabel: '正在同步…',
                  icon: Icons.cloud_sync_rounded,
                  focused: true,
                  height: 38,
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  onPressed: () => ctrl.syncWebDav({
                    'url': _wdUrlCtrl.text.trim(),
                    'username': _wdUserCtrl.text.trim(),
                    'password': _wdPassCtrl.text,
                    'remotePath': 'iDuanJu/sync.idjbackup',
                  }),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _WorkbenchItem {
  final bool isHeader;
  final bool isSpacer;
  final String? bucketKey;
  final List<InstalledPlugin>? bucketPlugins;
  final bool collapsed;
  final InstalledPlugin? plugin;
  final bool isFirst;
  final bool isLast;

  const _WorkbenchItem._({
    this.isHeader = false,
    this.isSpacer = false,
    this.bucketKey,
    this.bucketPlugins,
    this.collapsed = false,
    this.plugin,
    this.isFirst = false,
    this.isLast = false,
  });

  factory _WorkbenchItem.header({
    required String bucketKey,
    required List<InstalledPlugin> plugins,
    required bool collapsed,
  }) =>
      _WorkbenchItem._(
        isHeader: true,
        bucketKey: bucketKey,
        bucketPlugins: plugins,
        collapsed: collapsed,
      );

  factory _WorkbenchItem.plugin({
    required String bucketKey,
    required InstalledPlugin plugin,
    required bool isFirst,
    required bool isLast,
  }) =>
      _WorkbenchItem._(
        bucketKey: bucketKey,
        plugin: plugin,
        isFirst: isFirst,
        isLast: isLast,
      );

  factory _WorkbenchItem.spacer() => const _WorkbenchItem._(isSpacer: true);
}

class _CircleBadge extends StatelessWidget {
  final String text;
  const _CircleBadge(this.text);

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(color: c.accentSoft, shape: BoxShape.circle),
      alignment: Alignment.center,
      child: Text(text, style: TextStyle(color: c.accent, fontSize: 18, fontWeight: FontWeight.w800)),
    );
  }
}

class _SettingSwitchRow extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _SettingSwitchRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline))),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(subtitle, style: TextStyle(color: c.secondary, fontSize: 12)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          YMToggleSwitch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}
