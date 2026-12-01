import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/doodle_kit.dart';
import '../theme/idj_theme.dart';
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
    _wdUrlCtrl.dispose();
    _wdUserCtrl.dispose();
    _wdPassCtrl.dispose();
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

  // ==================== 1. 插件与订阅 (Subscriptions & Plugins) ====================

  Widget _buildPluginsAndSubscriptions(IdjColors c, AppController ctrl) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 92),
      children: [
        YMDockSurface(
          radius: 18,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(12)),
                child: Icon(Icons.extension_rounded, color: c.accent, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('插件、订阅源与采集站中心',
                        style: TextStyle(color: c.text, fontSize: 15, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 2),
                    Text(
                      '支持在线订阅 (subscription.json)、本地 .idjplugin / 手机 .idjbackup 备份、粘贴文本与苹果 CMS 采集站',
                      style: TextStyle(color: c.secondary, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              YMAsyncButton(
                label: '粘贴安装',
                icon: Icons.content_paste_rounded,
                height: 34,
                onPressed: () => _openAddPluginModal(initialTab: 1),
              ),
              if (ctrl.settings.enableMaccms) ...[
                const SizedBox(width: 8),
                YMAsyncButton(
                  label: '添加采集站',
                  icon: Icons.cloud_queue_rounded,
                  height: 34,
                  onPressed: () => _openAddPluginModal(initialTab: 2),
                ),
              ],
              const SizedBox(width: 8),
              YMAsyncButton(
                label: '添加链接 / 订阅',
                icon: Icons.add_rounded,
                filled: true,
                height: 34,
                loading: ctrl.importingSource,
                onPressed: () => _openAddPluginModal(initialTab: 0),
              ),
            ],
          ),
        ),
        if (ctrl.importingSource) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(Icons.hourglass_top_rounded, size: 14, color: c.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  ctrl.importingElapsedSec >= 8
                      ? '${ctrl.importingStatusText}（${ctrl.importingElapsedSec}s · 当前网络较慢，正在等待远端响应）'
                      : '${ctrl.importingStatusText}（${ctrl.importingElapsedSec}s）',
                  style: TextStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ],
        if (ctrl.subscriptions.isNotEmpty) ...[
          const SizedBox(height: 22),
          YMDoodleSectionHeader(
            title: '插件订阅源',
            note: '${ctrl.subscriptions.length} 个',
            trailing: MouseRegion(
              cursor: ctrl.importingSource ? SystemMouseCursors.progress : SystemMouseCursors.click,
              child: GestureDetector(
                onTap: ctrl.importingSource ? null : ctrl.refreshAllSubscriptions,
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: ctrl.importingSource ? c.accent.withValues(alpha: 0.25) : c.accent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.refresh_rounded, color: ctrl.importingSource ? c.accent : c.onAccent, size: 15),
                      const SizedBox(width: 5),
                      Text(
                        ctrl.importingSource ? '刷新中 ${ctrl.importingElapsedSec}s…' : '刷新全部订阅 / 检查更新',
                        style: TextStyle(
                          color: ctrl.importingSource ? c.accent : c.onAccent,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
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
                              style: TextStyle(color: c.secondary, fontSize: 12, fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback)),
                        ],
                      ),
                    ),
                    YMAsyncIconButton(
                      icon: Icons.delete_outline_rounded,
                      tooltip: '移除订阅记录',
                      onPressed: () async {
                        await ctrl.core?.invoke('plugin.remove_subscription', {'url': sub.url});
                        await ctrl.refreshSnapshot();
                      },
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
            child: Text('当前为零内置空壳状态。点击上方「添加链接 / 订阅」，或直接将 .idjplugin / .idjbackup 文件拖进窗口即可安装。',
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
                          style: TextStyle(color: c.secondary, fontSize: 11.5, fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback),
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
                  YMAsyncButton(
                    label: '配置',
                    icon: Icons.tune_rounded,
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    onPressed: () async {
                      await showDialog(
                        context: context,
                        builder: (_) => PluginConfigDialog(ctrl: ctrl, pluginId: pl.id),
                      );
                    },
                  ),
                  const SizedBox(width: 8),
                  YMAsyncButton(
                    label: '测试',
                    loadingLabel: '测试中',
                    focused: true,
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    onPressed: () => ctrl.testPlugin(pl.id),
                  ),
                  const SizedBox(width: 8),
                  YMAsyncButton(
                    label: '清数据',
                    loadingLabel: '清理中',
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    onPressed: () => ctrl.clearPluginData(pl.id),
                  ),
                  const SizedBox(width: 10),
                  YMToggleSwitch(value: pl.enabled, onChanged: (v) => ctrl.togglePlugin(pl.id, v)),
                  const SizedBox(width: 6),
                  YMAsyncIconButton(
                    icon: Icons.delete_outline_rounded,
                    tooltip: '卸载插件',
                    onPressed: () => ctrl.removePlugin(pl.id),
                  ),
                ],
              ),
            );
          }),
        if (ctrl.settings.enableMaccms || ctrl.maccmsSites.isNotEmpty) ...[
          const SizedBox(height: 26),
          YMDoodleSectionHeader(
            title: '苹果 CMS 采集站',
            note: '${ctrl.maccmsSites.length} 个',
            trailing: YMAsyncButton(
              label: '添加采集站',
              icon: Icons.add_rounded,
              focused: true,
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              onPressed: () => _openAddPluginModal(initialTab: 2),
            ),
          ),
          const SizedBox(height: 10),
          if (ctrl.maccmsSites.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Text('暂未添加苹果 CMS v10 接口，点击右侧「添加采集站」填入公开 HTTPS 采集地址即可聚合检索。',
                  style: TextStyle(color: c.secondary, fontSize: 13)),
            )
          else
            ...ctrl.maccmsSites.map((site) => Container(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline))),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: site.enabled ? c.accent : c.tertiary,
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
                                Text(site.name,
                                    style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w700)),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(6)),
                                  child: Text('MacCMS',
                                      style: TextStyle(color: c.secondary, fontSize: 11, fontWeight: FontWeight.w600)),
                                ),
                                if (site.adult) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: c.danger.withValues(alpha: 0.18),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text('18+',
                                        style: TextStyle(color: c.danger, fontSize: 10.5, fontWeight: FontWeight.w700)),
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
                )),
        ],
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
                title: '点击关闭按钮时最小化到系统托盘',
                subtitle: '开启后点右上角 × 将隐藏到托盘后台运行；关闭时点 × 直接彻底退出',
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
