import 'dart:async';
import 'dart:io';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';
import '../core/app_controller.dart';
import '../theme/doodle_kit.dart';
import '../theme/idj_theme.dart';
import '../theme/skeleton_kit.dart';
import 'detail_actor_screens.dart';
import 'discover_screen.dart';
import 'home_screen.dart';
import 'music_now_playing_overlay.dart';
import 'music_screen.dart';
import 'player_screen.dart';
import 'plugins_screen.dart';
import 'tvbox_comic_screens.dart';

/// Direction 1 · Obsidian Doodle Desktop Shell (Frameless titlebar, floating crayon rail, drag-drop, ⌘K, mini music dock).
class DesktopShell extends StatefulWidget {
  final AppController ctrl;
  const DesktopShell({super.key, required this.ctrl});

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  bool _draggingFile = false;
  final _cmdSearchCtrl = TextEditingController();
  Timer? _suggestTimer;
  String _lastSyncedSearchQuery = '';

  @override
  void dispose() {
    _suggestTimer?.cancel();
    _cmdSearchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final palette = ctrl.settings.darkMode ? IdjColors.darkPalette : IdjColors.lightPalette;

    return IdjThemeScope(
      colors: palette,
      child: Builder(
        builder: (context) {
          final c = context.idj;
          final inPlayer = ctrl.activeTab == NavTab.player || ctrl.miniDramaWindowMode;
          final viewingMusicNowPlayingTab =
              ctrl.activeTab == NavTab.music && ctrl.musicSubTab == 3;
          final showMiniMusic = ctrl.currentTrack != null &&
              !inPlayer &&
              !ctrl.musicNowPlayingOpen &&
              !viewingMusicNowPlayingTab;

          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () {
                if (!ctrl.commandPaletteOpen) ctrl.ensureHotSearchLoaded();
                ctrl.setCommandPalette(!ctrl.commandPaletteOpen);
              },
              const SingleActivator(LogicalKeyboardKey.keyK, control: true): () {
                if (!ctrl.commandPaletteOpen) ctrl.ensureHotSearchLoaded();
                ctrl.setCommandPalette(!ctrl.commandPaletteOpen);
              },
              const SingleActivator(LogicalKeyboardKey.keyH, meta: true, shift: true): () =>
                  ctrl.toggleBossHide(),
              const SingleActivator(LogicalKeyboardKey.escape): () {
                if (ctrl.commandPaletteOpen) {
                  ctrl.setCommandPalette(false);
                } else if (ctrl.musicNowPlayingOpen ||
                    ctrl.inspectingActor != null ||
                    ctrl.inspectingDetail != null) {
                  ctrl.closeOverlays();
                }
              },
            },
            child: Focus(
              autofocus: true,
              child: DropTarget(
                onDragEntered: (_) => setState(() => _draggingFile = true),
                onDragExited: (_) => setState(() => _draggingFile = false),
                onDragDone: (details) async {
                  setState(() => _draggingFile = false);
                  for (final f in details.files) {
                    await ctrl.handleDroppedFile(f.path);
                  }
                },
                child: Scaffold(
                  backgroundColor: c.bg,
                  body: Stack(
                    children: [
                      // Active Screen Canvas
                      Positioned.fill(
                        child: _buildActiveScreen(ctrl),
                      ),

                      // 42:58 Cinema Detail Overlay (preserves underlying tab & scroll position)
                      if (ctrl.inspectingDetail != null)
                        Positioned.fill(
                          child: DramaDetailScreen(ctrl: ctrl),
                        ),

                      // Actor Profile & Filmography Overlay
                      if (ctrl.inspectingActor != null)
                        Positioned.fill(
                          child: ActorProfileScreen(ctrl: ctrl),
                        ),

                      // Integrated Transparent Desktop Titlebar (hidden in Player & 9:16 mini PiP)
                      if (!ctrl.miniDramaWindowMode && !inPlayer)
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          height: 50,
                          child: _buildTopTitlebar(c, ctrl, inPlayer),
                        ),

                      // Left Floating Obsidian Doodle Navigation Rail (auto-hidden in Player)
                      if (!inPlayer)
                        Positioned(
                          left: 14,
                          top: 0,
                          bottom: 0,
                          child: Center(child: _buildFloatingRail(c, ctrl)),
                        ),

                      // Bottom-Right Floating Yimeng Mini Music Dock (persistent across tabs incl. Music!)
                      if (showMiniMusic)
                        Positioned(
                          right: 22,
                          bottom: 18,
                          child: _buildMiniMusicDock(c, ctrl),
                        ),

                      // Global Full-Bleed Music Now Playing Overlay (opened by tapping Mini Bar without leaving current tab!)
                      if (ctrl.musicNowPlayingOpen)
                        Positioned.fill(
                          child: MusicNowPlayingOverlay(ctrl: ctrl),
                        ),

                      // Drag-Drop Overlay Halo
                      if (_draggingFile)
                        Positioned.fill(
                          child: Container(
                            color: c.bg.withValues(alpha: 0.84),
                            padding: const EdgeInsets.all(36),
                            child: CustomPaint(
                              painter: SketchRimPainter(
                                color: c.accent,
                                radius: 24,
                                strokeWidth: 2,
                                dash: 10,
                                gap: 7,
                              ),
                              child: Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.file_download_outlined, color: c.accent, size: 42),
                                    const SizedBox(height: 12),
                                    Text(
                                      '松手导入 .idjplugin / MusicFree / M3U / .idjbackup 或播放本地视频',
                                      style: TextStyle(color: c.text, fontSize: 16, fontWeight: FontWeight.w700),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),

                      // ⌘K Global Command Palette Modal
                      if (ctrl.commandPaletteOpen)
                        _buildCommandPalette(c, ctrl),

                      // Quiet Obsidian Toast (width-clamped so long errors never overflow)
                      if (ctrl.toastMessage != null)
                        Positioned(
                          top: 60,
                          left: 0,
                          right: 0,
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 440),
                              child: YMDockSurface(
                                radius: 999,
                                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                                child: Text(
                                  ctrl.toastMessage!,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: c.text, fontSize: 13, fontWeight: FontWeight.w600),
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
        },
      ),
    );
  }

  Widget _buildActiveScreen(AppController ctrl) {
    if (!ctrl.initialized) {
      return const YMBootHomeSkeleton();
    }
    return switch (ctrl.activeTab) {
      NavTab.home => HomeScreen(ctrl: ctrl),
      NavTab.discover => DiscoverScreen(ctrl: ctrl),
      NavTab.player => PlayerScreen(ctrl: ctrl),
      NavTab.tvbox => TvBoxScreen(ctrl: ctrl),
      NavTab.comic => ComicScreen(ctrl: ctrl),
      NavTab.music => MusicScreen(ctrl: ctrl),
      NavTab.plugins => PluginsScreen(ctrl: ctrl),
    };
  }

  Widget _buildTopTitlebar(IdjColors c, AppController ctrl, bool inPlayer) {
    final sources = ctrl.videoSources;
    return DragToMoveArea(
      child: Container(
        padding: EdgeInsets.only(left: Platform.isMacOS ? 78 : 18, right: 18),
        alignment: Alignment.center,
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: Image.asset('assets/app_icon.png', width: 22, height: 22),
            ),
            const SizedBox(width: 8),
            Text(
              'i短剧',
              style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w800),
            ),
            const SizedBox(width: 18),
            // Source channels on Home (dynamic from installed plugins; zero novel!)
            if (ctrl.activeTab == NavTab.home &&
                ctrl.inspectingDetail == null &&
                ctrl.inspectingActor == null &&
                sources.isNotEmpty)
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: sources.map((s) {
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: YMDoodleTab(
                          label: s.$2,
                          active: ctrl.activeSourceId == s.$1,
                          onTap: () => ctrl.selectHomeSource(s.$1),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              )
            else
              const Spacer(),

            // Unified Right Controls (YMControlSurface — zero discordant glass pills!)
            if (!inPlayer) ...[
              if (ctrl.floatingVideoActive) ...[
                YMControlSurface(
                  radius: 999,
                  height: 34,
                  focused: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  tooltip: '独立悬浮窗播放中 — 点击无缝回到主窗口',
                  onTap: ctrl.restoreFloatingVideoToMain,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.picture_in_picture_alt_rounded, size: 15, color: c.accent),
                      const SizedBox(width: 6),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Text(
                          '悬浮窗 · ${ctrl.activeDetail?.title ?? ctrl.activeLiveChannelTitle ?? "播放中"}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text('回主窗', style: TextStyle(color: c.secondary, fontSize: 11.5)),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                YMControlSurface(
                  circle: true,
                  width: 32,
                  height: 32,
                  tooltip: '关闭独立悬浮窗',
                  onTap: ctrl.closeFloatingVideo,
                  child: Icon(Icons.close_rounded, size: 15, color: c.secondary),
                ),
                const SizedBox(width: 8),
              ] else if (ctrl.hasActiveVideo) ...[
                YMControlSurface(
                  radius: 999,
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  tooltip: '回到正在播放的画面',
                  onTap: () => ctrl.setTab(NavTab.player),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.play_circle_outline_rounded, size: 15, color: c.accent),
                      const SizedBox(width: 5),
                      Text('继续播放', style: TextStyle(color: c.text, fontSize: 12.5, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
              ],
              YMControlSurface(
                radius: 999,
                height: 34,
                width: 210,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                onTap: () {
                  ctrl.ensureHotSearchLoaded();
                  ctrl.setCommandPalette(true);
                },
                child: Row(
                  children: [
                    YMTabIcon(glyph: YMTabGlyph.search, size: 14, colorOverride: c.secondary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '搜索剧集、歌曲',
                        style: TextStyle(color: c.tertiary, fontSize: 12.5),
                      ),
                    ),
                    Text('⌘K', style: TextStyle(color: c.secondary, fontSize: 11, fontFamily: 'Menlo')),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              YMControlSurface(
                circle: true,
                width: 34,
                height: 34,
                tooltip: ctrl.settings.darkMode ? '切到暖纸昼光' : '切到深黑曜石',
                onTap: ctrl.toggleTheme,
                child: Icon(
                  ctrl.settings.darkMode ? Icons.wb_sunny_outlined : Icons.dark_mode_outlined,
                  size: 16,
                  color: c.text,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFloatingRail(IdjColors c, AppController ctrl) {
    final items = <(NavTab, YMTabGlyph, String)>[
      (NavTab.home, YMTabGlyph.home, '首页'),
      (NavTab.discover, YMTabGlyph.discover, '找剧'),
      if (ctrl.settings.enableTvbox) (NavTab.tvbox, YMTabGlyph.tvbox, 'TVBox'),
      if (ctrl.comicPlugins.isNotEmpty) (NavTab.comic, YMTabGlyph.comic, '漫画'),
      (NavTab.music, YMTabGlyph.music, '音乐'),
      (NavTab.plugins, YMTabGlyph.profile, '我的'),
    ];
    final expanded = ctrl.railExpanded;
    return YMDockSurface(
      radius: 28,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: expanded ? 168 : 48,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ...items.map((it) {
              final active = ctrl.activeTab == it.$1;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Tooltip(
                    message: expanded ? '' : it.$3,
                    child: GestureDetector(
                      onTap: () => ctrl.setTab(it.$1),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        height: 42,
                        padding: EdgeInsets.symmetric(horizontal: expanded ? 12 : 0),
                        decoration: BoxDecoration(
                          color: active ? c.text.withValues(alpha: 0.11) : Colors.transparent,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisAlignment:
                              expanded ? MainAxisAlignment.start : MainAxisAlignment.center,
                          children: [
                            YMTabIcon(glyph: it.$2, size: 20, active: active),
                            if (expanded) ...[
                              const SizedBox(width: 11),
                              Text(
                                it.$3,
                                style: TextStyle(
                                  color: active ? c.accent : c.text,
                                  fontSize: 13.5,
                                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
            const SizedBox(height: 6),
            Divider(color: c.hairline, height: 1, indent: 8, endIndent: 8),
            const SizedBox(height: 6),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: ctrl.toggleRailExpanded,
                child: SizedBox(
                  height: 32,
                  child: Icon(
                    expanded ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
                    color: c.secondary,
                    size: 18,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMiniMusicDock(IdjColors c, AppController ctrl) {
    final t = ctrl.currentTrack!;
    final frac = ctrl.musicDuration.inMilliseconds > 0
        ? (ctrl.musicPosition.inMilliseconds / ctrl.musicDuration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Tooltip(
        message: '点击原地展开歌词与播放详情（不切换当前页面）',
        child: GestureDetector(
          onTap: () => ctrl.setMusicNowPlayingOpen(true),
          child: YMDockSurface(
            radius: 22,
            padding: const EdgeInsets.fromLTRB(10, 7, 8, 5),
            child: SizedBox(
              width: 344,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      ClipOval(
                        child: t.cover.isNotEmpty
                            ? Image.network(
                                t.cover,
                                width: 34,
                                height: 34,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => Container(
                                  width: 34,
                                  height: 34,
                                  color: c.surface,
                                  child: Icon(Icons.music_note_rounded, color: c.accent, size: 17),
                                ),
                              )
                            : Container(
                                width: 34,
                                height: 34,
                                color: c.surface,
                                child: Icon(Icons.music_note_rounded, color: c.accent, size: 17),
                              ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              t.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: c.text, fontSize: 13, fontWeight: FontWeight.w700),
                            ),
                            Text(
                              t.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: c.secondary, fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                      YMCrayonWave(active: ctrl.musicPlaying, width: 20, height: 11),
                      const SizedBox(width: 4),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                        iconSize: 18,
                        tooltip: '上一首',
                        onPressed: ctrl.playPrevMusic,
                        icon: Icon(Icons.skip_previous_rounded, color: c.secondary),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                        iconSize: 21,
                        tooltip: ctrl.musicPlaying ? '暂停' : '播放',
                        onPressed: () => ctrl.musicPlayer.playOrPause(),
                        icon: Icon(
                          ctrl.musicPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                          color: c.accent,
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                        iconSize: 18,
                        tooltip: '下一首',
                        onPressed: ctrl.playNextMusic,
                        icon: Icon(Icons.skip_next_rounded, color: c.secondary),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: SizedBox(
                      height: 2,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Container(color: c.hairline),
                          FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: frac,
                            child: Container(color: c.accent),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCommandPalette(IdjColors c, AppController ctrl) {
    if (ctrl.searchQuery != _lastSyncedSearchQuery) {
      _lastSyncedSearchQuery = ctrl.searchQuery;
      if (_cmdSearchCtrl.text != ctrl.searchQuery) {
        _cmdSearchCtrl.text = ctrl.searchQuery;
        _cmdSearchCtrl.selection = TextSelection.collapsed(offset: _cmdSearchCtrl.text.length);
      }
    }
    final searchablePlugins = ctrl.videoOnlyPlugins.where((p) => p.hasCap('search')).toList();

    return Positioned.fill(
      child: GestureDetector(
        onTap: () => ctrl.setCommandPalette(false),
        child: Container(
          color: Colors.black.withValues(alpha: 0.52),
          alignment: const Alignment(0, -0.28),
          child: GestureDetector(
            onTap: () {},
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620, maxHeight: 540),
              child: YMDockSurface(
                radius: 20,
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    YMTextField(
                      controller: _cmdSearchCtrl,
                      placeholder: '聚合搜索短剧、影视、音乐，支持游标翻页与实时联想…',
                      leadingIcon: Icons.search_rounded,
                      onChanged: (q) {
                        _lastSyncedSearchQuery = q;
                        _suggestTimer?.cancel();
                        _suggestTimer = Timer(const Duration(milliseconds: 280), () {
                          ctrl.fetchSuggestions(q);
                        });
                      },
                      onSubmitted: (q) {
                        _lastSyncedSearchQuery = q.trim();
                        ctrl.searchAllMedia(q);
                        ctrl.searchMusic(q);
                      },
                    ),
                    if (searchablePlugins.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 30,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: [
                            YMControlSurface(
                              radius: 999,
                              focused: ctrl.searchPluginId.isEmpty,
                              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
                              onTap: () => ctrl.setSearchPluginFilter(''),
                              child: Text(
                                '全部片源',
                                style: TextStyle(
                                  color: ctrl.searchPluginId.isEmpty ? c.accent : c.secondary,
                                  fontSize: 11.5,
                                  fontWeight: ctrl.searchPluginId.isEmpty ? FontWeight.w700 : FontWeight.w500,
                                ),
                              ),
                            ),
                            ...searchablePlugins.map((p) {
                              final on = ctrl.searchPluginId == p.id;
                              return Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: YMControlSurface(
                                  radius: 999,
                                  focused: on,
                                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
                                  onTap: () => ctrl.setSearchPluginFilter(p.id),
                                  child: Text(
                                    p.name,
                                    style: TextStyle(
                                      color: on ? c.accent : c.secondary,
                                      fontSize: 11.5,
                                      fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                                    ),
                                  ),
                                ),
                              );
                            }),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    if (ctrl.searchingMedia)
                      const YMSearchPaletteSkeleton()
                    else if (ctrl.searchResults.isNotEmpty)
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: ctrl.searchResults.length + (ctrl.searchHasMore ? 1 : 0),
                          separatorBuilder: (_, _) => Divider(color: c.hairline, height: 1),
                          itemBuilder: (_, i) {
                            if (i == ctrl.searchResults.length) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(vertical: 10),
                                child: Center(
                                  child: ctrl.loadingMoreSearch
                                      ? const YMLoadMoreSkeletonPill(label: '加载下一页搜索结果…')
                                      : YMControlSurface(
                                          radius: 999,
                                          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
                                          onTap: () => ctrl.searchAllMedia(ctrl.searchQuery, loadMore: true),
                                          child: Text(
                                            '加载更多搜索结果',
                                            style: TextStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w700),
                                          ),
                                        ),
                                ),
                              );
                            }
                            final item = ctrl.searchResults[i];
                            return ListTile(
                              dense: true,
                              leading: item.cover.isNotEmpty
                                  ? ClipRRect(
                                      borderRadius: BorderRadius.circular(6),
                                      child: Image.network(item.cover, width: 32, height: 42, fit: BoxFit.cover,
                                          errorBuilder: (_, _, _) => const SizedBox(width: 32)),
                                    )
                                  : null,
                              title: Text(item.title, style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w600)),
                              subtitle: Text(item.displayMeta.isNotEmpty ? item.displayMeta : item.remarks,
                                  style: TextStyle(color: c.secondary, fontSize: 12)),
                              trailing: Text(item.pluginId.split('.').last,
                                  style: TextStyle(color: c.tertiary, fontSize: 11, fontFamily: 'Menlo')),
                              onTap: () {
                                ctrl.setCommandPalette(false);
                                ctrl.openDetail(item);
                              },
                            );
                          },
                        ),
                      )
                    else if (ctrl.searchSuggestions.isNotEmpty)
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: ctrl.searchSuggestions.length,
                          separatorBuilder: (_, _) => Divider(color: c.hairline, height: 1),
                          itemBuilder: (_, i) {
                            final item = ctrl.searchSuggestions[i];
                            return ListTile(
                              dense: true,
                              leading: Icon(Icons.auto_awesome_rounded, color: c.accent, size: 16),
                              title: Text(item.title, style: TextStyle(color: c.text, fontSize: 13.5)),
                              trailing: Text('直达详情', style: TextStyle(color: c.tertiary, fontSize: 11.5)),
                              onTap: () {
                                ctrl.setCommandPalette(false);
                                ctrl.openDetail(item);
                              },
                            );
                          },
                        ),
                      )
                    else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (ctrl.hotSearchItems.isNotEmpty) ...[
                            Text('热门剧集直达', style: TextStyle(color: c.tertiary, fontSize: 11.5, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 7,
                              runSpacing: 7,
                              children: ctrl.hotSearchItems.take(8).map((hot) {
                                return YMControlSurface(
                                  radius: 999,
                                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                                  onTap: () {
                                    ctrl.setCommandPalette(false);
                                    ctrl.openDetail(hot);
                                  },
                                  child: Text(
                                    hot.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: c.text, fontSize: 12),
                                  ),
                                );
                              }).toList(),
                            ),
                            const SizedBox(height: 14),
                          ],
                          _QuickCmdRow(
                            icon: Icons.explore_outlined,
                            label: '打开找剧（榜单 · 7行多维筛选 · 剧星榜）',
                            onTap: () {
                              ctrl.setCommandPalette(false);
                              ctrl.setTab(NavTab.discover);
                            },
                          ),
                          _QuickCmdRow(
                            icon: Icons.album_outlined,
                            label: '打开译梦音乐台（发现 · 排行 · 典藏 · 5 源聚合）',
                            onTap: () {
                              ctrl.setCommandPalette(false);
                              ctrl.setTab(NavTab.music);
                            },
                          ),
                          _QuickCmdRow(
                            icon: Icons.qr_code_scanner_rounded,
                            label: '打开「我的」进行插件扫码登录与订阅刷新',
                            onTap: () {
                              ctrl.setCommandPalette(false);
                              ctrl.setTab(NavTab.plugins);
                            },
                          ),
                          if (ctrl.hasActiveVideo)
                            _QuickCmdRow(
                              icon: Icons.picture_in_picture_alt_rounded,
                              label: '弹出独立置顶悬浮窗（边看边找剧，支持游戏置顶）',
                              onTap: () {
                                ctrl.setCommandPalette(false);
                                ctrl.popOutFloatingVideo();
                              },
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickCmdRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _QuickCmdRow({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    return ListTile(
      dense: true,
      leading: Icon(icon, color: c.accent, size: 18),
      title: Text(label, style: TextStyle(color: c.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
      onTap: onTap,
    );
  }
}
