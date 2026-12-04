import 'dart:async';
import 'dart:io';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import '../core/app_controller.dart';
import '../core/search_grouper.dart';
import '../theme/doodle_kit.dart';
import '../theme/idj_theme.dart';
import '../theme/motion_kit.dart';
import '../theme/skeleton_kit.dart';
import '../widgets/desktop_chrome.dart';
import '../widgets/source_manage_modal.dart';
import 'detail_actor_screens.dart';
import 'discover_screen.dart';
import 'home_screen.dart';
import 'music_now_playing_overlay.dart';
import 'music_screen.dart';
import 'novel_screen.dart';
import 'onboarding_overlay.dart';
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
  final _cmdSearchFocus = FocusNode(debugLabel: 'DesktopCommandSearch');
  final _cmdPickerFilterCtrl = TextEditingController();
  bool _cmdPickerOpen = false;
  bool _groupSameTitle = true;
  final Set<String> _expandedSearchGroups = {};
  bool _cmdOpenedByKeyboard = true;
  Timer? _suggestTimer;
  String _lastSyncedSearchQuery = '';
  final Set<NavTab> _visitedTabs = {NavTab.home};
  NavTab _lastActiveTab = NavTab.home;
  int _tabDirection = 1;
  bool _miniBarManualCollapsed = false;
  Offset? _miniBarOffset;

  @override
  void dispose() {
    _suggestTimer?.cancel();
    _cmdSearchCtrl.dispose();
    _cmdSearchFocus.dispose();
    _cmdPickerFilterCtrl.dispose();
    super.dispose();
  }

  Rect _miniMusicDockRect(Size bounds, AppController ctrl) {
    final autoCompact = ctrl.activeTab == NavTab.comic;
    final collapsed = _miniBarManualCollapsed || autoCompact;
    final dockW = collapsed ? 54.0 : 388.0;
    final dockH = collapsed ? 54.0 : 58.0;
    final maxX = (bounds.width - dockW - 14).clamp(14.0, bounds.width);
    final maxY = (bounds.height - dockH - 14).clamp(56.0, bounds.height);
    final raw = _miniBarOffset ?? Offset(maxX - 8, maxY - 4);
    final left = raw.dx.clamp(14.0, maxX);
    final top = raw.dy.clamp(56.0, maxY);
    return Rect.fromLTWH(left, top, dockW, dockH);
  }

  Widget? _buildDetailOriginPreview(IdjColors c, AppController ctrl) {
    final cover = ctrl.inspectingDetail?.cover ?? IdjMotionOrigin.detailCoverUrl ?? '';
    if (cover.isEmpty) return null;
    return DecoratedBox(
      decoration: BoxDecoration(color: c.surface),
      child: Image.network(
        cover,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => ColoredBox(color: c.surface),
      ),
    );
  }

  Widget? _buildActorOriginPreview(IdjColors c, AppController ctrl) {
    final avatar = ctrl.inspectingActor?.actor.avatar ?? IdjMotionOrigin.actorAvatarUrl ?? '';
    if (avatar.isEmpty) return null;
    return DecoratedBox(
      decoration: BoxDecoration(color: c.surface),
      child: Image.network(
        avatar,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => ColoredBox(color: c.surface),
      ),
    );
  }

  Widget? _buildMiniDockOriginPreview(IdjColors c, AppController ctrl) {
    final track = ctrl.currentTrack;
    if (track == null) return null;
    return Container(
      color: c.dockBg,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      alignment: Alignment.center,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: track.cover.isNotEmpty
                ? Image.network(
                    track.cover,
                    width: 64,
                    height: 64,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => Container(
                      width: 64,
                      height: 64,
                      color: c.surface,
                      child: Icon(Icons.music_note_rounded, color: c.accent, size: 28),
                    ),
                  )
                : Container(
                    width: 64,
                    height: 64,
                    color: c.surface,
                    child: Icon(Icons.music_note_rounded, color: c.accent, size: 28),
                  ),
          ),
          const SizedBox(width: 16),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.text, fontSize: 18, fontWeight: FontWeight.w800),
                ),
                if (track.artist.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: c.secondary, fontSize: 13),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 18),
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
            child: Icon(
              ctrl.musicPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              color: c.onAccent,
              size: 24,
            ),
          ),
        ],
      ),
    );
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
          final inImmersive = inPlayer ||
              (ctrl.activeTab == NavTab.comic && ctrl.comicImmersive) ||
              (ctrl.activeTab == NavTab.tvbox && ctrl.tvImmersive);
          final viewingMusicNowPlayingTab =
              ctrl.activeTab == NavTab.music && ctrl.musicSubTab == 3;
          final showMiniMusic = ctrl.currentTrack != null &&
              !inPlayer &&
              !ctrl.musicNowPlayingOpen &&
              !viewingMusicNowPlayingTab &&
              !(ctrl.activeTab == NavTab.tvbox && ctrl.tvImmersive);

          if (ctrl.activeTab != NavTab.player) {
            _visitedTabs.add(ctrl.activeTab);
            if (ctrl.activeTab != _lastActiveTab) {
              final oldIdx = _cachedTabs.indexOf(_lastActiveTab);
              final newIdx = _cachedTabs.indexOf(ctrl.activeTab);
              if (oldIdx >= 0 && newIdx >= 0 && oldIdx != newIdx) {
                _tabDirection = newIdx > oldIdx ? 1 : -1;
              }
              _lastActiveTab = ctrl.activeTab;
            }
          }

          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () {
                _cmdOpenedByKeyboard = true;
                if (!ctrl.commandPaletteOpen) ctrl.ensureHotSearchLoaded();
                ctrl.setCommandPalette(!ctrl.commandPaletteOpen);
              },
              const SingleActivator(LogicalKeyboardKey.keyK, control: true): () {
                _cmdOpenedByKeyboard = true;
                if (!ctrl.commandPaletteOpen) ctrl.ensureHotSearchLoaded();
                ctrl.setCommandPalette(!ctrl.commandPaletteOpen);
              },
              const SingleActivator(LogicalKeyboardKey.keyH, meta: true, shift: true): () =>
                  ctrl.toggleBossHide(),
              const SingleActivator(LogicalKeyboardKey.f11): () {
                if (ctrl.activeTab == NavTab.player && !ctrl.miniDramaWindowMode) {
                  ctrl.togglePlayerFullScreen();
                } else if (ctrl.activeTab == NavTab.tvbox) {
                  ctrl.setTvImmersive(!ctrl.tvImmersive);
                }
              },
              const SingleActivator(LogicalKeyboardKey.escape): () {
                if (ctrl.pendingDomainAuth != null) {
                  ctrl.resolvePendingDomainAuth(null);
                } else if (ctrl.sourceManageOpen) {
                  ctrl.setSourceManageOpen(false);
                } else if (ctrl.commandPaletteOpen) {
                  ctrl.setCommandPalette(false);
                } else if (ctrl.musicNowPlayingOpen ||
                    ctrl.inspectingActor != null ||
                    ctrl.inspectingDetail != null) {
                  ctrl.closeOverlays();
                } else if (ctrl.windowFullScreen) {
                  ctrl.togglePlayerFullScreen(false);
                } else if (ctrl.activeTab == NavTab.comic && ctrl.comicImmersive) {
                  ctrl.setComicImmersive(false);
                } else if (ctrl.activeTab == NavTab.tvbox && ctrl.tvImmersive) {
                  ctrl.setTvImmersive(false);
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
                  body: LayoutBuilder(
                    builder: (shellCtx, shellBox) {
                      final detailOrigin = IdjMotionOrigin.toLocalRect(
                        shellCtx,
                        IdjMotionOrigin.freshDetailRect,
                      );
                      final actorOrigin = IdjMotionOrigin.toLocalRect(
                        shellCtx,
                        IdjMotionOrigin.freshActorRect,
                      );
                      final miniDockCollapsed =
                          _miniBarManualCollapsed || ctrl.activeTab == NavTab.comic;
                      final miniDockOrigin = ctrl.currentTrack != null
                          ? _miniMusicDockRect(shellBox.biggest, ctrl)
                          : null;

                      return Stack(
                      children: [
                        // Active Screen Canvas (keep-alive tabs + directional continuity transitions)
                        Positioned.fill(
                          child: _buildActiveScreen(c, ctrl),
                        ),

                        // Mode b: 42:58 Cinema Detail Overlay (card-rect origin morph, opaque, interruptible)
                        Positioned.fill(
                          child: IdjRectMorphOverlay(
                            visible: ctrl.inspectingDetail != null,
                            originRect: detailOrigin,
                            originRadius: IdjMotionOrigin.detailRadius,
                            surfaceColor: c.bg,
                            duration: IdjMotion.expand,
                            originPreview: _buildDetailOriginPreview(c, ctrl),
                            child: ctrl.inspectingDetail != null
                                ? DramaDetailScreen(
                                    key: ValueKey('detail_${ctrl.inspectingDetail!.sid}'),
                                    ctrl: ctrl,
                                    initialDetail: ctrl.inspectingDetail,
                                  )
                                : null,
                          ),
                        ),

                        // Mode b: Actor Profile & Filmography Overlay (card/avatar-rect origin morph, opaque, interruptible)
                        Positioned.fill(
                          child: IdjRectMorphOverlay(
                            visible: ctrl.inspectingActor != null,
                            originRect: actorOrigin,
                            originRadius: IdjMotionOrigin.actorRadius,
                            surfaceColor: c.bg,
                            duration: IdjMotion.expand,
                            originPreview: _buildActorOriginPreview(c, ctrl),
                            child: ctrl.inspectingActor != null
                                ? ActorProfileScreen(
                                    key: ValueKey('actor_${ctrl.inspectingActor!.actor.id}'),
                                    ctrl: ctrl,
                                    initialProfile: ctrl.inspectingActor,
                                  )
                                : null,
                          ),
                        ),

                        // Integrated Transparent Desktop Titlebar (hidden in Player / Comic Fullscreen / TV Immersive)
                        if (!ctrl.miniDramaWindowMode && !inImmersive)
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            height: 50,
                            child: _buildTopTitlebar(c, ctrl, inPlayer),
                          ),

                        // Left Floating Obsidian Doodle Navigation Rail (auto-hidden in Player & Immersive modes)
                        if (!inImmersive)
                          Positioned(
                            left: 14,
                            top: 0,
                            bottom: 0,
                            child: Center(child: _buildFloatingRail(c, ctrl)),
                          ),

                        // Freely Draggable & Collapsible Yimeng Mini Music Dock (auto-tucks in Comic Reader!)
                        if (showMiniMusic)
                          _buildDraggableMiniMusicDock(c, ctrl, shellBox.biggest),

                        // Mode c: Global Full-Bleed Music Now Playing Overlay (morphs from mini dock rect, opaque, interruptible)
                        Positioned.fill(
                          child: IdjRectMorphOverlay(
                            visible: ctrl.musicNowPlayingOpen,
                            originRect: miniDockOrigin,
                            originRadius: miniDockCollapsed ? 27.0 : 29.0,
                            surfaceColor: c.bg,
                            duration: IdjMotion.miniDockExpand,
                            originPreview: _buildMiniDockOriginPreview(c, ctrl),
                            child: ctrl.musicNowPlayingOpen
                                ? MusicNowPlayingOverlay(
                                    key: const ValueKey('music_overlay'),
                                    ctrl: ctrl,
                                  )
                                : null,
                          ),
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

                        // Mode d: ⌘K Global Command Palette Modal (top-anchored continuity + focus transfer/return)
                        Positioned.fill(
                          child: IdjTopAnchoredOverlay(
                            visible: ctrl.commandPaletteOpen,
                            keyboardTriggered: _cmdOpenedByKeyboard,
                            initialFocusNode: _cmdSearchFocus,
                            onDismiss: () {
                              _cmdPickerOpen = false;
                              ctrl.setCommandPalette(false);
                            },
                            child: ctrl.commandPaletteOpen
                                ? _buildCommandPalette(c, ctrl)
                                : null,
                          ),
                        ),

                        // Mode f: Top-right corner-anchored Source Management Modal
                        Positioned.fill(
                          child: IdjCornerRevealOverlay(
                            visible: ctrl.sourceManageOpen,
                            originAlignment: Alignment.topRight,
                            duration: IdjMotion.drawer,
                            child: ctrl.sourceManageOpen
                                ? SourceManageModal(
                                    key: const ValueKey('source_manage'),
                                    ctrl: ctrl,
                                    onClose: () => ctrl.setSourceManageOpen(false),
                                  )
                                : null,
                          ),
                        ),

                        // First-Launch Interactive Onboarding Guide
                        Positioned.fill(
                          child: IgnorePointer(
                            ignoring: !ctrl.showOnboarding,
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 220),
                              switchInCurve: Curves.easeOutCubic,
                              transitionBuilder: _modalFadeScaleTransition,
                              child: ctrl.showOnboarding
                                  ? OnboardingOverlay(
                                      key: const ValueKey('onboarding'),
                                      ctrl: ctrl,
                                    )
                                  : const SizedBox.shrink(),
                            ),
                          ),
                        ),

                        // Global Interactive Importing Progress Banner (prevents silent freeze on slow networks)
                        if (ctrl.importingSource)
                          Positioned(
                            top: 56,
                            left: 0,
                            right: 0,
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 520),
                                child: YMDockSurface(
                                  radius: 16,
                                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.cloud_download_outlined, size: 16, color: c.accent),
                                          const SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              ctrl.importingElapsedSec >= 8
                                                  ? '${ctrl.importingStatusText}（${ctrl.importingElapsedSec}s · 网络较慢，请稍候…）'
                                                  : '${ctrl.importingStatusText}（${ctrl.importingElapsedSec}s）',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(color: c.text, fontSize: 12.8, fontWeight: FontWeight.w700),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 7),
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(999),
                                        child: LinearProgressIndicator(
                                          minHeight: 3,
                                          backgroundColor: c.hairline,
                                          valueColor: AlwaysStoppedAnimation<Color>(c.accent),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),

                        // Quiet Obsidian Toast (width-clamped so long errors never overflow)
                        if (ctrl.toastMessage != null)
                          Positioned(
                            top: ctrl.importingSource ? 114 : 60,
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

                        // Runtime Plugin Domain Permission Prompt (#79)
                        if (ctrl.pendingDomainAuth != null)
                          Positioned.fill(
                            child: _DomainAuthModal(
                              req: ctrl.pendingDomainAuth!,
                              onSelectRule: ctrl.resolvePendingDomainAuth,
                            ),
                          ),
                      ],
                    );
                    },
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  static Widget _modalFadeScaleTransition(Widget child, Animation<double> anim) {
    final scaleAnim = Tween<double>(begin: 0.965, end: 1.0)
        .animate(CurvedAnimation(parent: anim, curve: IdjMotion.continuityCurve));
    return FadeTransition(
      opacity: anim,
      child: ScaleTransition(scale: scaleAnim, child: child),
    );
  }

  static const _cachedTabs = <NavTab>[
    NavTab.home,
    NavTab.discover,
    NavTab.tvbox,
    NavTab.comic,
    NavTab.novel,
    NavTab.music,
    NavTab.plugins,
  ];

  Widget _buildTabWidget(NavTab tab, AppController ctrl) => switch (tab) {
        NavTab.home => HomeScreen(ctrl: ctrl),
        NavTab.discover => DiscoverScreen(ctrl: ctrl),
        NavTab.tvbox => TvBoxScreen(ctrl: ctrl),
        NavTab.comic => ComicScreen(ctrl: ctrl),
        NavTab.novel => NovelScreen(ctrl: ctrl),
        NavTab.music => MusicScreen(ctrl: ctrl),
        NavTab.plugins => PluginsScreen(ctrl: ctrl),
        NavTab.player => const SizedBox.shrink(),
      };

  Widget _buildActiveScreen(IdjColors c, AppController ctrl) {
    if (!ctrl.initialized) {
      return const YMBootHomeSkeleton();
    }
    final inPlayer = ctrl.activeTab == NavTab.player || ctrl.miniDramaWindowMode;
    return Stack(
      fit: StackFit.expand,
      children: [
        // Keep-alive tab layers: inactive tabs go strictly Offstage + TickerMode(false)
        // so ZERO bleed-through or frozen opacity can EVER occur, while scroll/image state stays warm!
        for (final tab in _cachedTabs)
          if (_visitedTabs.contains(tab))
            Positioned.fill(
              key: ValueKey('keepalive_${tab.name}'),
              child: _KeepAliveTabLayer(
                active: !inPlayer && ctrl.activeTab == tab,
                direction: _tabDirection,
                bgColor: c.bg,
                child: _buildTabWidget(tab, ctrl),
              ),
            ),

        // Full-bleed Video Player layer with smooth fade-in transition
        Positioned.fill(
          child: IgnorePointer(
            ignoring: !inPlayer,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              child: inPlayer
                  ? PlayerScreen(key: const ValueKey('player_screen'), ctrl: ctrl)
                  : const SizedBox.shrink(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTopTitlebar(IdjColors c, AppController ctrl, bool inPlayer) {
    final sources = ctrl.videoSources;
    final topItems = ctrl.homeTopBarItems;
    final allSources = ctrl.allVideoSources;
    final hiddenCount = (allSources.length - sources.length).clamp(0, 999);
    final showHomeSourceBar = ctrl.activeTab == NavTab.home &&
        ctrl.inspectingDetail == null &&
        ctrl.inspectingActor == null &&
        allSources.isNotEmpty;

    return SizedBox(
      height: 50,
      child: Stack(
        fit: StackFit.expand,
        children: [
          WindowDragSurface(ctrl: ctrl),
          Container(
            padding: EdgeInsets.only(left: Platform.isMacOS ? 84 : 16, right: Platform.isMacOS ? 18 : 10),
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
              const SizedBox(width: 14),
              // Source channels on Home (direct mouse-wheel horizontal scroll + left/right arrows + Manage modal!)
              if (showHomeSourceBar) ...[
                Expanded(
                  child: topItems.isEmpty
                      ? Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '已收起全部 $hiddenCount 个片源',
                            style: TextStyle(color: c.tertiary, fontSize: 12.5),
                          ),
                        )
                      : HorizontalWheelScrollView(
                          height: 42,
                          child: IdjSlidingCapsuleTabs(
                            itemCount: topItems.length,
                            selectedIndex: topItems.indexWhere((it) => it.kind == 'folder'
                                ? it.members.any((m) => m.$1 == ctrl.activeSourceId)
                                : ctrl.activeSourceId == it.id),
                            height: 33,
                            spacing: 6,
                            capsuleColor: c.accentSoft,
                            capsuleBorderColor: c.accentLine,
                            itemBuilder: (idx, on) {
                              final it = topItems[idx];
                              final isFolder = it.kind == 'folder';
                              return GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onSecondaryTapDown: (details) => _showTopBarContextMenu(
                                  context,
                                  c,
                                  ctrl,
                                  details.globalPosition,
                                  it,
                                ),
                                onTap: () {
                                  if (isFolder) {
                                    if (on) {
                                      ctrl.editingHomeFolderId = it.id;
                                      ctrl.setSourceManageOpen(true);
                                    } else {
                                      ctrl.selectHomeFolder(it.id);
                                    }
                                  } else {
                                    ctrl.selectHomeSource(it.id);
                                  }
                                },
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: Container(
                                    height: 33,
                                    padding: const EdgeInsets.symmetric(horizontal: 12),
                                    alignment: Alignment.center,
                                    child: isFolder
                                        ? Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                _folderIconData(it.icon),
                                                size: 14,
                                                color: on ? c.accent : c.secondary,
                                              ),
                                              const SizedBox(width: 5),
                                              Text(
                                                it.label,
                                                style: TextStyle(
                                                  color: on ? c.text : c.secondary,
                                                  fontSize: 13.5,
                                                  fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                                                ),
                                              ),
                                              const SizedBox(width: 5),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1),
                                                decoration: BoxDecoration(
                                                  color: on ? c.accent : c.surface,
                                                  borderRadius: BorderRadius.circular(999),
                                                ),
                                                child: Text(
                                                  '${it.count}',
                                                  style: IdjFonts.monoStyle(
                                                    color: on ? c.onAccent : c.secondary,
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.w800,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          )
                                        : Text(
                                            it.label,
                                            style: TextStyle(
                                              color: on ? c.text : c.secondary,
                                              fontSize: 13.5,
                                              fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                                            ),
                                          ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                ),
                const SizedBox(width: 6),
                YMControlSurface(
                  radius: 999,
                  height: 30,
                  focused: hiddenCount > 0,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  tooltip: '顶部片源管理：排序、置顶、收起隐藏（滚轮可直接横滑源栏）',
                  onTap: () => ctrl.setSourceManageOpen(true),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.tune_rounded, size: 13.5, color: hiddenCount > 0 ? c.accent : c.secondary),
                      const SizedBox(width: 4),
                      Text(
                        hiddenCount > 0 ? '管理 ($hiddenCount隐)' : '管理',
                        style: TextStyle(
                          color: hiddenCount > 0 ? c.accent : c.secondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
              ] else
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
                  width: 196,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  onTap: () {
                    _cmdOpenedByKeyboard = false;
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
                      Text(
                        Platform.isMacOS ? '⌘K' : 'Ctrl+K',
                        style: IdjFonts.monoStyle(color: c.secondary, fontSize: 10.5),
                      ),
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
              if (!Platform.isMacOS) ...[
                const SizedBox(width: 10),
                Container(width: 1, height: 18, color: c.hairline),
                const SizedBox(width: 6),
                WindowCaptionButtons(ctrl: ctrl),
              ],
            ],
          ),
        ),
        ],
      ),
    );
  }

  Widget _buildFloatingRail(IdjColors c, AppController ctrl) {
    final items = <(NavTab, YMTabGlyph, String)>[
      (NavTab.home, YMTabGlyph.home, '首页'),
      (NavTab.discover, YMTabGlyph.discover, '找剧'),
      if (ctrl.settings.enableTvbox) (NavTab.tvbox, YMTabGlyph.tvbox, 'TVBox'),
      if (ctrl.comicPlugins.isNotEmpty) (NavTab.comic, YMTabGlyph.comic, '漫画'),
      if (ctrl.novelPlugins.isNotEmpty) (NavTab.novel, YMTabGlyph.novel, '小说'),
      (NavTab.music, YMTabGlyph.music, '音乐'),
      (NavTab.plugins, YMTabGlyph.profile, '我的'),
    ];
    final expanded = ctrl.railExpanded;
    final selectedIdx = items.indexWhere((it) => it.$1 == ctrl.activeTab);
    return YMDockSurface(
      radius: 28,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
      child: SizedBox(
        width: expanded ? 168 : 48,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IdjSlidingCapsuleRail(
              itemCount: items.length,
              selectedIndex: selectedIdx,
              expanded: expanded,
              capsuleColor: c.text.withValues(alpha: 0.11),
              capsuleBorderColor: c.accentLine.withValues(alpha: 0.32),
              itemBuilder: (idx, active) {
                final it = items[idx];
                return MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Tooltip(
                    message: expanded ? '' : it.$3,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => ctrl.setTab(it.$1),
                      child: Container(
                        height: 42,
                        padding: EdgeInsets.symmetric(horizontal: expanded ? 12 : 0),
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
                );
              },
            ),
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

  Widget _buildDraggableMiniMusicDock(IdjColors c, AppController ctrl, Size bounds) {
    final t = ctrl.currentTrack!;
    final autoCompact = ctrl.activeTab == NavTab.comic;
    final collapsed = _miniBarManualCollapsed || autoCompact;
    final dockW = collapsed ? 54.0 : 388.0;
    final dockH = collapsed ? 54.0 : 58.0;
    final maxX = (bounds.width - dockW - 14).clamp(14.0, bounds.width);
    final maxY = (bounds.height - dockH - 14).clamp(56.0, bounds.height);
    final raw = _miniBarOffset ?? Offset(maxX - 8, maxY - 4);
    final left = raw.dx.clamp(14.0, maxX);
    final top = raw.dy.clamp(56.0, maxY);

    final frac = ctrl.musicDuration.inMilliseconds > 0
        ? (ctrl.musicPosition.inMilliseconds / ctrl.musicDuration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    return Positioned(
      left: left,
      top: top,
      child: GestureDetector(
        onPanUpdate: (details) {
          setState(() {
            final cur = _miniBarOffset ?? Offset(left, top);
            _miniBarOffset = Offset(
              (cur.dx + details.delta.dx).clamp(14.0, maxX),
              (cur.dy + details.delta.dy).clamp(56.0, maxY),
            );
          });
        },
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          switchInCurve: Curves.easeOutCubic,
          child: collapsed
              ? Tooltip(
                  key: const ValueKey('mini_collapsed'),
                  message: '${t.title} · 拖动移动位置 / 点击展开音乐条 / 双击打开全屏播放',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.grab,
                    child: GestureDetector(
                      onTap: () {
                        if (autoCompact) {
                          ctrl.setMusicNowPlayingOpen(true);
                        } else {
                          setState(() => _miniBarManualCollapsed = false);
                        }
                      },
                      onDoubleTap: () => ctrl.setMusicNowPlayingOpen(true),
                      child: Container(
                        width: 54,
                        height: 54,
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: c.dockBg,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: ctrl.musicPlaying ? c.accent : c.hairline,
                            width: ctrl.musicPlaying ? 1.8 : 1.0,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.36),
                              blurRadius: 16,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ClipOval(
                              child: t.cover.isNotEmpty
                                  ? Image.network(
                                      t.cover,
                                      fit: BoxFit.cover,
                                      gaplessPlayback: true,
                                      errorBuilder: (_, _, _) => Container(
                                        color: c.surface,
                                        child: Icon(Icons.music_note_rounded, color: c.accent, size: 22),
                                      ),
                                    )
                                  : Container(
                                      color: c.surface,
                                      child: Icon(Icons.music_note_rounded, color: c.accent, size: 22),
                                    ),
                            ),
                            Align(
                              alignment: Alignment.bottomRight,
                              child: Container(
                                width: 18,
                                height: 18,
                                decoration: BoxDecoration(
                                  color: c.accent,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  ctrl.musicPlaying ? Icons.graphic_eq_rounded : Icons.play_arrow_rounded,
                                  color: c.onAccent,
                                  size: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                )
              : MouseRegion(
                  key: const ValueKey('mini_expanded'),
                  cursor: SystemMouseCursors.click,
                  child: Tooltip(
                    message: '拖动可任意挪动位置 · 点击原地展开音乐播放页',
                    child: GestureDetector(
                      onTap: () => ctrl.setMusicNowPlayingOpen(true),
                      child: YMDockSurface(
                        radius: 22,
                        padding: const EdgeInsets.fromLTRB(10, 7, 10, 6),
                        child: SizedBox(
                          width: 368,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  MouseRegion(
                                    cursor: SystemMouseCursors.grab,
                                    child: Padding(
                                      padding: const EdgeInsets.only(right: 4),
                                      child: Icon(Icons.drag_indicator_rounded, size: 15, color: c.tertiary),
                                    ),
                                  ),
                                  ClipOval(
                                    child: t.cover.isNotEmpty
                                        ? Image.network(
                                            t.cover,
                                            width: 34,
                                            height: 34,
                                            fit: BoxFit.cover,
                                            gaplessPlayback: true,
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
                                  const SizedBox(width: 9),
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
                                  YMCrayonWave(active: ctrl.musicPlaying, width: 18, height: 11),
                                  const SizedBox(width: 2),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                                    iconSize: 17,
                                    tooltip: '上一首',
                                    onPressed: ctrl.playPrevMusic,
                                    icon: Icon(Icons.skip_previous_rounded, color: c.secondary),
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                    iconSize: 20,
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
                                    constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                                    iconSize: 17,
                                    tooltip: '下一首',
                                    onPressed: ctrl.playNextMusic,
                                    icon: Icon(Icons.skip_next_rounded, color: c.secondary),
                                  ),
                                  const SizedBox(width: 2),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                                    iconSize: 16,
                                    tooltip: '收起为悬浮唱片小球',
                                    onPressed: () => setState(() => _miniBarManualCollapsed = true),
                                    icon: Icon(Icons.unfold_less_rounded, color: c.secondary),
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
                ),
        ),
      ),
    );
  }

  static IconData _folderIconData(String icon) => switch (icon) {
        'bolt' => Icons.bolt_rounded,
        'film' => Icons.movie_rounded,
        'server' => Icons.dns_rounded,
        'sparkles' => Icons.auto_awesome_rounded,
        _ => Icons.folder_rounded,
      };

  Future<void> _showTopBarContextMenu(
    BuildContext context,
    IdjColors c,
    AppController ctrl,
    Offset pos,
    ({String kind, String id, String label, int count, String icon, List<(String, String, String)> members}) item,
  ) async {
    final isFolder = item.kind == 'folder';
    final folders = ctrl.settings.homeFolders;
    final res = await showIdjCornerMenu<String>(
      context: context,
      globalPosition: Offset(pos.dx, pos.dy + 6),
      backgroundColor: c.elevated,
      borderColor: c.hairline,
      entries: isFolder
          ? <IdjCornerMenuEntry<String>>[
              IdjCornerMenuEntry(
                value: 'edit_folder',
                child: Row(children: [
                  Icon(Icons.edit_note_rounded, size: 17, color: c.secondary),
                  const SizedBox(width: 9),
                  Text('编辑文件夹', style: TextStyle(color: c.text, fontSize: 13)),
                ]),
              ),
              IdjCornerMenuEntry(
                value: 'edit_folder',
                child: Row(children: [
                  Icon(Icons.add_circle_outline_rounded, size: 16, color: c.secondary),
                  const SizedBox(width: 9),
                  Text('添加 / 移出片源', style: TextStyle(color: c.text, fontSize: 13)),
                ]),
              ),
              IdjCornerMenuEntry(
                value: 'search_folder',
                child: Row(children: [
                  Icon(Icons.search_rounded, size: 16, color: c.accent),
                  const SizedBox(width: 9),
                  Text('仅在此文件夹搜剧', style: TextStyle(color: c.text, fontSize: 13)),
                ]),
              ),
              IdjCornerMenuEntry(
                value: 'disable_folder',
                child: Row(children: [
                  Icon(Icons.pause_circle_outline_rounded, size: 16, color: c.secondary),
                  const SizedBox(width: 9),
                  Text('整组停用片源', style: TextStyle(color: c.text, fontSize: 13)),
                ]),
              ),
              IdjCornerMenuEntry(
                value: 'pin_top',
                child: Row(children: [
                  Icon(Icons.push_pin_outlined, size: 16, color: c.secondary),
                  const SizedBox(width: 9),
                  Text('置顶此文件夹', style: TextStyle(color: c.text, fontSize: 13)),
                ]),
              ),
              const IdjCornerMenuEntry.divider(),
              const IdjCornerMenuEntry(
                value: 'dissolve_folder',
                child: Row(children: [
                  Icon(Icons.delete_outline_rounded, size: 16, color: Color(0xFFFF453A)),
                  SizedBox(width: 9),
                  Text('解散文件夹', style: TextStyle(color: Color(0xFFFF453A), fontSize: 13, fontWeight: FontWeight.w600)),
                ]),
              ),
            ]
          : <IdjCornerMenuEntry<String>>[
              IdjCornerMenuEntry(
                value: 'pin_top',
                child: Row(children: [
                  Icon(Icons.push_pin_outlined, size: 16, color: c.secondary),
                  const SizedBox(width: 9),
                  Text('置顶到最前', style: TextStyle(color: c.text, fontSize: 13)),
                ]),
              ),
              ...folders.map((f) => IdjCornerMenuEntry(
                    value: 'move_to:${f.id}',
                    child: Row(children: [
                      Icon(Icons.folder_outlined, size: 16, color: c.accent),
                      const SizedBox(width: 9),
                      Expanded(child: Text('加入「${f.name}」(${f.sourceKeys.length})', style: TextStyle(color: c.text, fontSize: 12.8))),
                    ]),
                  )),
              IdjCornerMenuEntry(
                value: 'new_folder_with_src',
                child: Row(children: [
                  Icon(Icons.create_new_folder_outlined, size: 16, color: c.accent),
                  const SizedBox(width: 9),
                  Text('新建文件夹并移入…', style: TextStyle(color: c.accent, fontSize: 13, fontWeight: FontWeight.w600)),
                ]),
              ),
              IdjCornerMenuEntry(
                value: 'rename_alias',
                child: Row(children: [
                  Icon(Icons.edit_outlined, size: 16, color: c.secondary),
                  const SizedBox(width: 9),
                  Text('修改顶栏短别名', style: TextStyle(color: c.text, fontSize: 13)),
                ]),
              ),
              IdjCornerMenuEntry(
                value: 'fold_src',
                child: Row(children: [
                  Icon(Icons.visibility_off_outlined, size: 16, color: c.secondary),
                  const SizedBox(width: 9),
                  Text('仅从顶栏收起 (保留搜剧)', style: TextStyle(color: c.text, fontSize: 13)),
                ]),
              ),
              const IdjCornerMenuEntry.divider(),
              const IdjCornerMenuEntry(
                value: 'disable_src',
                child: Row(children: [
                  Icon(Icons.pause_circle_outline_rounded, size: 16, color: Color(0xFFFF453A)),
                  SizedBox(width: 9),
                  Text('停用该片源', style: TextStyle(color: Color(0xFFFF453A), fontSize: 13, fontWeight: FontWeight.w600)),
                ]),
              ),
            ],
    );

    if (res == null || !context.mounted) return;
    if (res == 'edit_folder') {
      ctrl.editingHomeFolderId = item.id;
      ctrl.setSourceManageOpen(true);
    } else if (res == 'search_folder') {
      ctrl.setSearchPluginFilter('folder:${item.id}');
      ctrl.setCommandPalette(true);
    } else if (res == 'disable_folder') {
      await ctrl.disableFolderSourcesBatch(item.id);
    } else if (res == 'pin_top') {
      await ctrl.pinTopBarToken(isFolder ? 'folder:${item.id}' : item.id);
    } else if (res == 'dissolve_folder') {
      await ctrl.dissolveHomeFolder(item.id);
      ctrl.showToast('已解散「${item.label}」，片源已放回顶栏');
    } else if (res.startsWith('move_to:')) {
      final fid = res.substring('move_to:'.length);
      await ctrl.moveSourceToHomeFolder(item.id, fid);
      ctrl.showToast('已移入文件夹');
    } else if (res == 'new_folder_with_src') {
      final created = await ctrl.createHomeFolder(name: '精选分组', sourceIds: [item.id]);
      ctrl.editingHomeFolderId = created.id;
      ctrl.setSourceManageOpen(true);
    } else if (res == 'rename_alias') {
      _promptRenameAlias(context, c, ctrl, item.id, item.label);
    } else if (res == 'fold_src') {
      await ctrl.setHomeSourceHidden(item.id, true);
      ctrl.showToast('已从顶栏收起「${item.label}」（全局搜索仍可用）');
    } else if (res == 'disable_src') {
      await ctrl.disableSourceById(item.id);
    }
  }

  Future<void> _promptRenameAlias(BuildContext context, IdjColors c, AppController ctrl, String sourceId, String currentLabel) async {
    final textCtrl = TextEditingController(text: ctrl.settings.homeAliases[sourceId] ?? currentLabel);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.elevated,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: c.hairline)),
        title: Text('修改顶栏短别名', style: TextStyle(color: c.text, fontSize: 16, fontWeight: FontWeight.w800)),
        content: SizedBox(
          width: 340,
          child: YMTextField(
            controller: textCtrl,
            placeholder: '输入短别名（留空恢复原名）…',
            leadingIcon: Icons.edit_outlined,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              ctrl.setHomeSourceAlias(sourceId, null);
              Navigator.of(ctx).pop();
            },
            child: Text('恢复原名', style: TextStyle(color: c.secondary)),
          ),
          TextButton(
            onPressed: () {
              ctrl.setHomeSourceAlias(sourceId, textCtrl.text);
              Navigator.of(ctx).pop();
            },
            child: Text('保存', style: TextStyle(color: c.accent, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }

  Widget _buildCommandPalette(IdjColors c, AppController ctrl) {
    if (ctrl.searchQuery != _lastSyncedSearchQuery) {
      _lastSyncedSearchQuery = ctrl.searchQuery;
      if (_cmdSearchCtrl.text != ctrl.searchQuery) {
        _cmdSearchCtrl.value = TextEditingValue(
          text: ctrl.searchQuery,
          selection: TextSelection.collapsed(offset: ctrl.searchQuery.length),
        );
      }
    }
    final allSearchable = ctrl.allVideoSources;
    final folders = ctrl.settings.homeFolders;
    final pinnedIds = ctrl.settings.pinnedSearchSources;
    final quickSources = <(String, String, String)>[];
    for (final pid in pinnedIds) {
      final hit = allSearchable.where((s) => s.$1 == pid).firstOrNull;
      if (hit != null) quickSources.add(hit);
    }
    if (ctrl.searchPluginId.isNotEmpty && !ctrl.searchPluginId.startsWith('folder:')) {
      final cur = allSearchable.where((s) => s.$1 == ctrl.searchPluginId).firstOrNull;
      if (cur != null && !quickSources.any((s) => s.$1 == cur.$1)) quickSources.insert(0, cur);
    }
    for (final s in allSearchable) {
      if (quickSources.length >= 4) break;
      if (!quickSources.any((x) => x.$1 == s.$1)) quickSources.add(s);
    }

    return ConstrainedBox(
      key: const ValueKey('cmd_palette'),
      constraints: const BoxConstraints(maxWidth: 640, maxHeight: 560),
      child: YMDockSurface(
        radius: 20,
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            YMTextField(
              controller: _cmdSearchCtrl,
              focusNode: _cmdSearchFocus,
              placeholder: '搜索短剧、影视、音乐（输入 @片源名 可直接锁定片源）…',
              leadingIcon: Icons.search_rounded,
              onChanged: (q) {
                final trimmed = q.trimLeft();
                _suggestTimer?.cancel();
                if (!trimmed.startsWith('@')) {
                  if (trimmed.isEmpty) {
                    if (ctrl.searchSuggestions.isNotEmpty) {
                      ctrl.fetchSuggestions('');
                    }
                  } else {
                    _suggestTimer = Timer(const Duration(milliseconds: 280), () {
                      ctrl.fetchSuggestions(q);
                    });
                  }
                }
              },
              onSubmitted: (q) {
                _suggestTimer?.cancel();
                _lastSyncedSearchQuery = q.trim();
                ctrl.searchAllMedia(q);
                ctrl.searchMusic(q);
              },
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _cmdSearchCtrl,
              builder: (_, val, _) {
                final rawQ = val.text.trimLeft();
                final atCandidates = (rawQ.startsWith('@') && !rawQ.contains(' '))
                    ? allSearchable.where((s) {
                        final kw = rawQ.substring(1).toLowerCase();
                        final disp = ctrl.displaySourceName(s.$1, s.$2).toLowerCase();
                        return kw.isEmpty || disp.contains(kw) || s.$1.toLowerCase().contains(kw);
                      }).take(6).toList()
                    : const <(String, String, String)>[];
                if (atCandidates.isEmpty) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text('@锁定片源:', style: TextStyle(color: c.secondary, fontSize: 11.5)),
                      ),
                      ...atCandidates.map((s) => YMControlSurface(
                            radius: 999,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            onTap: () {
                              _cmdSearchCtrl.clear();
                              ctrl.setSearchPluginFilter(s.$1);
                              _cmdSearchFocus.requestFocus();
                            },
                            child: Text(ctrl.displaySourceName(s.$1, s.$2), style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700)),
                          )),
                    ],
                  ),
                );
              },
            ),
                    if (allSearchable.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: HorizontalWheelScrollView(
                              height: 30,
                              showArrows: false,
                              child: Row(
                                children: [
                                  YMControlSurface(
                                    radius: 999,
                                    focused: ctrl.searchPluginId.isEmpty,
                                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
                                    onTap: () => ctrl.setSearchPluginFilter(''),
                                    child: Text(
                                      '全站并发',
                                      style: TextStyle(
                                        color: ctrl.searchPluginId.isEmpty ? c.accent : c.secondary,
                                        fontSize: 11.5,
                                        fontWeight: ctrl.searchPluginId.isEmpty ? FontWeight.w700 : FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  ...folders.map((f) {
                                    final tok = 'folder:${f.id}';
                                    final on = ctrl.searchPluginId == tok;
                                    return Padding(
                                      padding: const EdgeInsets.only(left: 6),
                                      child: YMControlSurface(
                                        radius: 999,
                                        focused: on,
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                        onTap: () => ctrl.setSearchPluginFilter(tok),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.folder_rounded, size: 12, color: on ? c.accent : c.secondary),
                                            const SizedBox(width: 4),
                                            Text(
                                              '${f.name} ${f.sourceKeys.length}',
                                              style: TextStyle(
                                                color: on ? c.accent : c.secondary,
                                                fontSize: 11.5,
                                                fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  }),
                                  ...quickSources.map((s) {
                                    final on = ctrl.searchPluginId == s.$1;
                                    final starred = ctrl.isPinnedSearchSource(s.$1);
                                    return Padding(
                                      padding: const EdgeInsets.only(left: 6),
                                      child: YMControlSurface(
                                        radius: 999,
                                        focused: on,
                                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
                                        onTap: () => ctrl.setSearchPluginFilter(s.$1),
                                        child: Text(
                                          '${starred ? "★ " : ""}${ctrl.displaySourceName(s.$1, s.$2)}',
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
                          ),
                          const SizedBox(width: 8),
                          YMControlSurface(
                            radius: 999,
                            focused: _cmdPickerOpen,
                            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
                            onTap: () => setState(() {
                              _cmdPickerOpen = !_cmdPickerOpen;
                              if (_cmdPickerOpen) _cmdPickerFilterCtrl.clear();
                            }),
                            child: Text(
                              '指定片源 (${allSearchable.length}) ${_cmdPickerOpen ? "▴" : "▾"}',
                              style: TextStyle(color: c.text, fontSize: 11.5, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (_cmdPickerOpen) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: c.surface.withValues(alpha: 0.86),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: c.hairline),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            YMTextField(
                              controller: _cmdPickerFilterCtrl,
                              placeholder: '输入片源名称或 ID 秒筛 · 点右侧 ★ 钉在搜索栏前排…',
                              leadingIcon: Icons.filter_alt_outlined,
                            ),
                            const SizedBox(height: 8),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 168),
                              child: ValueListenableBuilder<TextEditingValue>(
                                valueListenable: _cmdPickerFilterCtrl,
                                builder: (_, val, _) {
                                final fq = val.text.trim().toLowerCase();
                                final filtered = fq.isEmpty
                                    ? allSearchable
                                    : allSearchable.where((s) {
                                        final disp = ctrl.displaySourceName(s.$1, s.$2).toLowerCase();
                                        return disp.contains(fq) || s.$2.toLowerCase().contains(fq) || s.$1.toLowerCase().contains(fq);
                                      }).toList();
                                return GridView.builder(
                                  shrinkWrap: true,
                                  itemCount: filtered.length,
                                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: 3,
                                    mainAxisSpacing: 6,
                                    crossAxisSpacing: 6,
                                    childAspectRatio: 4.3,
                                  ),
                                  itemBuilder: (_, idx) {
                                    final s = filtered[idx];
                                    final sel = ctrl.searchPluginId == s.$1;
                                    final starred = ctrl.isPinnedSearchSource(s.$1);
                                    return YMControlSurface(
                                      radius: 10,
                                      focused: sel,
                                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                      onTap: () {
                                        setState(() => _cmdPickerOpen = false);
                                        ctrl.setSearchPluginFilter(s.$1);
                                      },
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              ctrl.displaySourceName(s.$1, s.$2),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: sel ? c.accent : c.text,
                                                fontSize: 12,
                                                fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                                              ),
                                            ),
                                          ),
                                          GestureDetector(
                                            onTap: () => ctrl.togglePinnedSearchSource(s.$1),
                                            child: Padding(
                                              padding: const EdgeInsets.only(left: 4),
                                              child: Text('★', style: TextStyle(color: starred ? c.accent : c.tertiary, fontSize: 13)),
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                );
                              }),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    if (ctrl.searchingMedia)
                      const YMSearchPaletteSkeleton()
                    else if (ctrl.searchResults.isNotEmpty) ...[
                      if (ctrl.searchPluginId.isEmpty || ctrl.searchPluginId.startsWith('folder:')) ...[
                        Builder(builder: (_) {
                          final groups = SearchResultGrouper.group(
                            ctrl.searchResults,
                            pinnedSourceIds: ctrl.settings.pinnedSearchSources.toSet(),
                          );
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              children: [
                                Text(
                                  _groupSameTitle
                                      ? '已聚合 ${groups.length} 部（共 ${ctrl.searchResults.length} 条）'
                                      : '平铺显示 · 共 ${ctrl.searchResults.length} 条',
                                  style: TextStyle(color: c.secondary, fontSize: 11.5, fontWeight: FontWeight.w600),
                                ),
                                const Spacer(),
                                YMControlSurface(
                                  radius: 999,
                                  focused: _groupSameTitle,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3.5),
                                  onTap: () => setState(() => _groupSameTitle = !_groupSameTitle),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        _groupSameTitle ? Icons.layers_rounded : Icons.view_list_rounded,
                                        size: 12.5,
                                        color: _groupSameTitle ? c.accent : c.secondary,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        _groupSameTitle ? '同名聚合' : '平铺显示',
                                        style: TextStyle(
                                          color: _groupSameTitle ? c.accent : c.secondary,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                      ],
                      Flexible(
                        child: Builder(builder: (_) {
                          final isMulti = ctrl.searchPluginId.isEmpty || ctrl.searchPluginId.startsWith('folder:');
                          final useGrouped = isMulti && _groupSameTitle;
                          final groups = useGrouped
                              ? SearchResultGrouper.group(
                                  ctrl.searchResults,
                                  pinnedSourceIds: ctrl.settings.pinnedSearchSources.toSet(),
                                )
                              : const <SearchResultGroup>[];
                          final rowCount = useGrouped ? groups.length : ctrl.searchResults.length;
                          String labelOf(String pluginId) {
                            final hit = allSearchable.where((s) => s.$1 == pluginId).firstOrNull;
                            return hit != null ? ctrl.displaySourceName(hit.$1, hit.$2) : pluginId.split('.').last;
                          }

                          return ListView.separated(
                            shrinkWrap: true,
                            itemCount: rowCount + (ctrl.searchHasMore ? 1 : 0),
                            separatorBuilder: (_, _) => Divider(color: c.hairline, height: 1),
                            itemBuilder: (_, i) {
                              if (i == rowCount) {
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
                              if (useGrouped) {
                                final group = groups[i];
                                final item = group.primary;
                                final expanded = _expandedSearchGroups.contains(group.key);
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    ListTile(
                                      dense: true,
                                      leading: item.cover.isNotEmpty
                                          ? ClipRRect(
                                              borderRadius: BorderRadius.circular(6),
                                              child: Image.network(item.cover, width: 32, height: 42, fit: BoxFit.cover,
                                                  errorBuilder: (_, _, _) => const SizedBox(width: 32)),
                                            )
                                          : null,
                                      title: Text(item.title, style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w600)),
                                      subtitle: Text(
                                        item.displayMeta.isNotEmpty ? item.displayMeta : item.remarks,
                                        style: TextStyle(color: c.secondary, fontSize: 12),
                                      ),
                                      trailing: group.sourceCount > 1
                                          ? YMControlSurface(
                                              radius: 999,
                                              focused: true,
                                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                                              onTap: () => setState(() {
                                                if (expanded) {
                                                  _expandedSearchGroups.remove(group.key);
                                                } else {
                                                  _expandedSearchGroups.add(group.key);
                                                }
                                              }),
                                              child: Text(
                                                '${group.sourceCount} 源 ${expanded ? "▴" : "▾"}',
                                                style: TextStyle(color: c.accent, fontSize: 11.5, fontWeight: FontWeight.w700),
                                              ),
                                            )
                                          : Text(labelOf(item.pluginId), style: IdjFonts.monoStyle(color: c.tertiary, fontSize: 11)),
                                      onTap: () {
                                        if (group.sourceCount > 1) {
                                          setState(() {
                                            if (expanded) {
                                              _expandedSearchGroups.remove(group.key);
                                            } else {
                                              _expandedSearchGroups.add(group.key);
                                            }
                                          });
                                        } else {
                                          ctrl.setCommandPalette(false);
                                          ctrl.openDetail(item);
                                        }
                                      },
                                    ),
                                    if (group.sourceCount > 1 && expanded)
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(48, 0, 12, 10),
                                        child: Wrap(
                                          spacing: 7,
                                          runSpacing: 7,
                                          children: group.items.map((variant) {
                                            final meta = variant.remarks.isNotEmpty
                                                ? variant.remarks
                                                : (variant.displayMeta.isNotEmpty ? variant.displayMeta : '');
                                            return YMControlSurface(
                                              radius: 10,
                                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                              onTap: () {
                                                ctrl.setCommandPalette(false);
                                                ctrl.openDetail(variant);
                                              },
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Text(
                                                    labelOf(variant.pluginId),
                                                    style: TextStyle(color: c.accent, fontSize: 11.5, fontWeight: FontWeight.w700),
                                                  ),
                                                  if (meta.isNotEmpty) ...[
                                                    Text(' · ', style: TextStyle(color: c.tertiary, fontSize: 11)),
                                                    ConstrainedBox(
                                                      constraints: const BoxConstraints(maxWidth: 160),
                                                      child: Text(
                                                        meta,
                                                        maxLines: 1,
                                                        overflow: TextOverflow.ellipsis,
                                                        style: TextStyle(color: c.secondary, fontSize: 11),
                                                      ),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            );
                                          }).toList(),
                                        ),
                                      ),
                                  ],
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
                                trailing: Text(labelOf(item.pluginId),
                                    style: IdjFonts.monoStyle(color: c.tertiary, fontSize: 11)),
                                onTap: () {
                                  ctrl.setCommandPalette(false);
                                  ctrl.openDetail(item);
                                },
                              );
                            },
                          );
                        }),
                      ),
                    ]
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
            );
  }
}

class _KeepAliveTabLayer extends StatefulWidget {
  final bool active;
  final int direction;
  final Color bgColor;
  final Widget child;

  const _KeepAliveTabLayer({
    required this.active,
    required this.direction,
    required this.bgColor,
    required this.child,
  });

  @override
  State<_KeepAliveTabLayer> createState() => _KeepAliveTabLayerState();
}

class _KeepAliveTabLayerState extends State<_KeepAliveTabLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac;
  late final Animation<double> _fade;

  @override
  void initState() {
    super.initState();
    _ac = AnimationController(
      vsync: this,
      duration: IdjMotion.capsule,
      value: widget.active ? 1.0 : 0.0,
    );
    _fade = CurvedAnimation(parent: _ac, curve: IdjMotion.continuityCurve);
  }

  @override
  void didUpdateWidget(covariant _KeepAliveTabLayer old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) {
      final reduced = IdjMotion.isReducedMotion(context);
      _ac.duration = reduced ? IdjMotion.reducedFade : IdjMotion.capsule;
      _ac.forward(from: 0.0);
    } else if (!widget.active && old.active) {
      _ac.value = 0.0;
    }
  }

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = IdjMotion.isReducedMotion(context);
    final dir = widget.direction >= 0 ? 1.0 : -1.0;
    return Offstage(
      offstage: !widget.active,
      child: TickerMode(
        enabled: widget.active,
        child: ColoredBox(
          color: widget.bgColor,
          child: AnimatedBuilder(
            animation: _fade,
            builder: (_, child) {
              if (reduced) {
                return Opacity(opacity: _fade.value.clamp(0.0, 1.0), child: child);
              }
              final offsetY = (1.0 - _fade.value) * 14.0 * dir;
              return Opacity(
                opacity: _fade.value.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(0, offsetY),
                  transformHitTests: false,
                  child: child,
                ),
              );
            },
            child: widget.child,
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

class _DomainAuthModal extends StatelessWidget {
  final PendingDomainAuthRequest req;
  final void Function(String? chosenRule) onSelectRule;

  const _DomainAuthModal({
    required this.req,
    required this.onSelectRule,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    return ColoredBox(
      color: Colors.black.withValues(alpha: 0.56),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: YMDockSurface(
            radius: 22,
            padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: c.accent.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.language_rounded, color: c.accent, size: 24),
                ),
                const SizedBox(height: 14),
                Text(
                  '允许插件访问新域名？',
                  style: TextStyle(
                    color: c.text,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '插件「${req.pluginName}」请求访问未声明的公网域名：',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: c.secondary, fontSize: 13),
                ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: c.bg.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: c.hairline, width: 0.8),
                  ),
                  child: SelectableText(
                    req.host,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: c.text,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '部分站点会定期更换域名或使用独立接口/图床域名。确认信任后会自动加入该插件的域名权限并继续加载。',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: c.tertiary, fontSize: 12, height: 1.45),
                ),
                const SizedBox(height: 18),
                if (req.wildcard != null) ...[
                  SizedBox(
                    width: double.infinity,
                    height: 40,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: c.accent,
                        foregroundColor: c.onAccent,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                      ),
                      onPressed: () => onSelectRule(req.wildcard),
                      child: Text(
                        '允许 ${req.wildcard}（含子域名）',
                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    height: 38,
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: c.text,
                        side: BorderSide(color: c.hairline),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                      ),
                      onPressed: () => onSelectRule(req.host),
                      child: Text(
                        '仅允许 ${req.host}',
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ] else
                  SizedBox(
                    width: double.infinity,
                    height: 40,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: c.accent,
                        foregroundColor: c.onAccent,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                      ),
                      onPressed: () => onSelectRule(req.host),
                      child: Text(
                        '允许 ${req.host}',
                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                const SizedBox(height: 6),
                TextButton(
                  onPressed: () => onSelectRule(null),
                  child: Text(
                    '拒绝 (Esc)',
                    style: TextStyle(color: c.secondary, fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
