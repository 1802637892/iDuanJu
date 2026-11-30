import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/doodle_kit.dart';
import '../theme/idj_theme.dart';
import 'detail_actor_screens.dart';

/// Complete Mobile-Parity Profile + Plugin Workbench (`我的 / 片源`):
/// 4 sub-tabs: 片库与账号 (QR Login + History + Favorites) / 插件与订阅 / 运行日志 / 设置与同步.
class PluginsScreen extends StatefulWidget {
  final AppController ctrl;
  const PluginsScreen({super.key, required this.ctrl});

  @override
  State<PluginsScreen> createState() => _PluginsScreenState();
}

class _PluginsScreenState extends State<PluginsScreen> {
  final _urlCtrl = TextEditingController();
  final _wdUrlCtrl = TextEditingController();
  final _wdUserCtrl = TextEditingController();
  final _wdPassCtrl = TextEditingController();
  int _subTab = 0; // 0: 片库与账号, 1: 插件与订阅, 2: 运行日志, 3: 设置与同步
  String? _selectedLogPluginId;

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
    _urlCtrl.dispose();
    _wdUrlCtrl.dispose();
    _wdUserCtrl.dispose();
    _wdPassCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickPluginFile() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['idjplugin', 'json', 'js', 'm3u', 'm3u8'],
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
      type: FileType.custom,
      allowedExtensions: ['idjbackup'],
    );
    final path = res?.files.single.path;
    if (path != null) await widget.ctrl.handleDroppedFile(path);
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
              YMDoodleTab(label: '片库与账号', active: _subTab == 0, onTap: () => setState(() => _subTab = 0)),
              const SizedBox(width: 8),
              YMDoodleTab(
                label: '插件与订阅 (${ctrl.plugins.length})',
                active: _subTab == 1,
                onTap: () => setState(() => _subTab = 1),
              ),
              const SizedBox(width: 8),
              YMDoodleTab(
                label: '运行日志',
                active: _subTab == 2,
                onTap: () {
                  setState(() => _subTab = 2);
                  ctrl.refreshLogs();
                },
              ),
              const SizedBox(width: 8),
              YMDoodleTab(label: '设置与同步', active: _subTab == 3, onTap: () => setState(() => _subTab = 3)),
              const Spacer(),
              YMControlSurface(
                radius: 999,
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                onTap: _pickPluginFile,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.add_box_outlined, size: 15, color: c.accent),
                    const SizedBox(width: 6),
                    Text('导入本地插件包', style: TextStyle(color: c.text, fontSize: 12.5, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(
            child: switch (_subTab) {
              0 => _buildLibraryAndAccounts(c, ctrl),
              1 => _buildPluginsAndSubscriptions(c, ctrl),
              2 => _buildLogsConsole(c, ctrl),
              _ => _buildSettingsAndSync(c, ctrl),
            },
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
              mainAxisExtent: 82,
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
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              prof.subtitle.isNotEmpty ? prof.subtitle : '已连接，观看进度与收藏自动同步',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: c.secondary, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      YMControlSurface(
                        radius: 999,
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                        onTap: () => ctrl.syncAccount(pl.id),
                        child: Text('同步', style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700)),
                      ),
                      const SizedBox(width: 6),
                      YMControlSurface(
                        radius: 999,
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                        onTap: () => ctrl.logoutAccount(pl.id),
                        child: Text('退出', style: TextStyle(color: c.secondary, fontSize: 12)),
                      ),
                    ] else ...[
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(color: c.accentSoft, shape: BoxShape.circle),
                        child: Icon(
                          pl.supportsQrLogin ? Icons.qr_code_scanner_rounded : Icons.person_outline_rounded,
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
                              pl.supportsQrLogin ? '扫码连接账号，同步观看进度、收藏与云歌单' : '该插件支持账号会话同步',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: c.secondary, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      if (pl.supportsQrLogin)
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => showDialog(
                              context: context,
                              builder: (_) => QrLoginDialog(ctrl: ctrl, pluginId: pl.id, pluginName: pl.name),
                            ),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                              decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(999)),
                              child: Text('去扫码', style: TextStyle(color: c.onAccent, fontSize: 12.5, fontWeight: FontWeight.w800)),
                            ),
                          ),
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
              ? YMControlSurface(
                  radius: 999,
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  onTap: ctrl.clearHistory,
                  child: Center(child: Text('清空历史', style: TextStyle(color: c.secondary, fontSize: 12))),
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

  // ==================== 1. 插件与订阅 (Subscriptions & Plugins) ====================

  Widget _buildPluginsAndSubscriptions(IdjColors c, AppController ctrl) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 92),
      children: [
        Row(
          children: [
            Expanded(
              child: YMTextField(
                controller: _urlCtrl,
                placeholder: '粘贴订阅地址 (subscription.json) / .idjplugin / MusicFree / M3U 链接',
                leadingIcon: Icons.link_rounded,
                onSubmitted: (v) async {
                  await ctrl.importUrlSmart(v);
                  _urlCtrl.clear();
                },
              ),
            ),
            const SizedBox(width: 10),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () async {
                  await ctrl.importUrlSmart(_urlCtrl.text);
                  _urlCtrl.clear();
                },
                child: Container(
                  height: 42,
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(14)),
                  child: Text('导入 / 订阅', style: TextStyle(color: c.onAccent, fontSize: 13.5, fontWeight: FontWeight.w800)),
                ),
              ),
            ),
          ],
        ),
        if (ctrl.subscriptions.isNotEmpty) ...[
          const SizedBox(height: 22),
          YMDoodleSectionHeader(
            title: '插件订阅源',
            note: '${ctrl.subscriptions.length} 个',
            trailing: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: ctrl.refreshAllSubscriptions,
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(999)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.refresh_rounded, color: c.onAccent, size: 15),
                      const SizedBox(width: 5),
                      Text('刷新全部订阅 / 检查更新',
                          style: TextStyle(color: c.onAccent, fontSize: 12.5, fontWeight: FontWeight.w800)),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          ...ctrl.subscriptions.map((sub) => Container(
                padding: const EdgeInsets.symmetric(vertical: 11),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline))),
                child: Row(
                  children: [
                    Icon(Icons.rss_feed_rounded, color: c.accent, size: 18),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(sub.name, style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w700)),
                          const SizedBox(height: 2),
                          Text('${sub.url}  ·  ${sub.pluginCount} 插件',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: c.secondary, fontSize: 12, fontFamily: 'Menlo')),
                        ],
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: '移除订阅记录',
                      onPressed: () async {
                        await ctrl.core?.invoke('plugin.remove_subscription', {'url': sub.url});
                        await ctrl.refreshSnapshot();
                      },
                      icon: Icon(Icons.delete_outline_rounded, color: c.secondary, size: 18),
                    ),
                  ],
                ),
              )),
        ],
        const SizedBox(height: 22),
        YMDoodleSectionHeader(title: '已安装插件', note: '${ctrl.plugins.length} 个（零内置空壳）'),
        const SizedBox(height: 10),
        if (ctrl.plugins.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Text('当前为零内置空壳状态。在上方粘贴订阅链接或直接将 .idjplugin 拖进窗口即可安装。',
                style: TextStyle(color: c.secondary, fontSize: 13.5)),
          )
        else
          ...ctrl.plugins.map((pl) {
            final hiddenByAdult = pl.adult && !ctrl.settings.showAdult;
            return Container(
              padding: const EdgeInsets.symmetric(vertical: 11),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline))),
              child: Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: pl.enabled && !hiddenByAdult ? c.accent : c.tertiary,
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
                            Text(pl.name, style: TextStyle(color: c.text, fontSize: 14.5, fontWeight: FontWeight.w700)),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(6)),
                              child: Text(pl.typeLabel, style: TextStyle(color: c.secondary, fontSize: 11, fontWeight: FontWeight.w600)),
                            ),
                            if (pl.adult) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: c.danger.withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  hiddenByAdult ? '18+ 已隐藏（设置中开启）' : '18+',
                                  style: TextStyle(color: c.danger, fontSize: 10.5, fontWeight: FontWeight.w700),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'v${pl.version}  ·  ${pl.id}${pl.lastLatencyMs != null ? "  ·  ${pl.lastLatencyMs}ms" : ""}',
                          style: TextStyle(color: c.secondary, fontSize: 11.5, fontFamily: 'Menlo'),
                        ),
                        if (pl.description.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(pl.description, maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: c.tertiary, fontSize: 12)),
                          ),
                      ],
                    ),
                  ),
                  YMControlSurface(
                    radius: 999,
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                    onTap: () => ctrl.testPlugin(pl.id),
                    child: Text('测试', style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(width: 8),
                  YMControlSurface(
                    radius: 999,
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                    onTap: () => ctrl.clearPluginData(pl.id),
                    child: Text('清数据', style: TextStyle(color: c.secondary, fontSize: 12)),
                  ),
                  const SizedBox(width: 10),
                  YMToggleSwitch(value: pl.enabled, onChanged: (v) => ctrl.togglePlugin(pl.id, v)),
                  const SizedBox(width: 6),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => ctrl.removePlugin(pl.id),
                    icon: Icon(Icons.delete_outline_rounded, size: 18, color: c.secondary),
                  ),
                ],
              ),
            );
          }),
      ],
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
              YMControlSurface(
                radius: 999,
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                onTap: () => ctrl.refreshLogs(),
                child: Center(child: Text('刷新', style: TextStyle(color: c.secondary, fontSize: 12.5))),
              ),
              const SizedBox(width: 8),
              YMControlSurface(
                radius: 999,
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                onTap: () async {
                  await ctrl.core?.invoke('logs.clear');
                  await ctrl.refreshLogs();
                },
                child: Center(child: Text('清空', style: TextStyle(color: c.secondary, fontSize: 12.5))),
              ),
              if (selectedId != null) ...[
                const SizedBox(width: 8),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: () => ctrl.testPlugin(selectedId),
                    child: Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(999)),
                      child: Text('测试解析', style: TextStyle(color: c.onAccent, fontSize: 12.5, fontWeight: FontWeight.w800)),
                    ),
                  ),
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
                            style: TextStyle(color: c.text, fontSize: 12.2, fontFamily: 'Menlo', height: 1.45),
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
              const YMDoodleSectionHeader(title: '桌面播放内核与弹幕'),
              const SizedBox(height: 10),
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
                subtitle: '顶部 18% 安全区无遮挡弹幕渲染，支持红果官方弹幕流',
                value: ctrl.settings.danmakuEnabled,
                onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(danmakuEnabled: v)),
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
                  YMControlSurface(
                    radius: 12,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    onTap: _importBackup,
                    child: Text('导入 .idjbackup', style: TextStyle(color: c.text, fontSize: 13, fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(width: 10),
                  YMControlSurface(
                    radius: 12,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    onTap: _exportBackup,
                    child: Text('导出 .idjbackup', style: TextStyle(color: c.text, fontSize: 13, fontWeight: FontWeight.w600)),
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
                child: YMControlSurface(
                  radius: 999,
                  focused: true,
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                  onTap: () => ctrl.syncWebDav({
                    'url': _wdUrlCtrl.text.trim(),
                    'username': _wdUserCtrl.text.trim(),
                    'password': _wdPassCtrl.text,
                    'remotePath': 'iDuanJu/sync.idjbackup',
                  }),
                  child: Text('立即双向同步', style: TextStyle(color: c.accent, fontSize: 13, fontWeight: FontWeight.w700)),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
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
