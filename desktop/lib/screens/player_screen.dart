import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../core/app_controller.dart';
import '../theme/doodle_kit.dart';
import '../theme/idj_theme.dart';
import '../theme/skeleton_kit.dart';
import '../widgets/danmaku_overlay.dart';
import '../widgets/desktop_chrome.dart';

enum _MiniSheet { none, episodes, rates }

/// Desktop Cinema & 9:16 Short-Drama Player — 1:1 mobile interaction parity
/// ported from `STV/Views/VerticalPlayerView.swift` & `STV/Views/PlayerV3.swift`.
class PlayerScreen extends StatefulWidget {
  final AppController ctrl;
  const PlayerScreen({super.key, required this.ctrl});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  final _focusNode = FocusNode();
  int _drawerTab = 0; // 0: 选集, 1: 画质/线路, 2: 弹幕
  int _epGroupIndex = 0;
  bool _showSpeedPopover = false;
  bool _chromeVisible = true;
  bool _scrubbing = false;
  double _scrubFraction = 0.0;
  bool _longPressSpeedActive = false;
  double _savedRateBeforeHold = 1.0;
  String? _osdText;
  Timer? _hideChromeTimer;
  Timer? _osdTimer;
  DateTime _lastWheelSwitch = DateTime.fromMillisecondsSinceEpoch(0);
  _MiniSheet _miniSheet = _MiniSheet.none;
  int _miniEpGroup = 0;
  bool _wasMiniMode = false;

  static const _speeds = [0.75, 1.0, 1.25, 1.5, 2.0, 3.0];
  static const int _epGroupSize = 30;

  @override
  void initState() {
    super.initState();
    _wasMiniMode = widget.ctrl.miniDramaWindowMode;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusNode.requestFocus();
        _syncEpisodeGroup();
        _rearmAutoHide();
      }
    });
  }

  @override
  void didUpdateWidget(covariant PlayerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.ctrl.miniDramaWindowMode != _wasMiniMode) {
      _wasMiniMode = widget.ctrl.miniDramaWindowMode;
      _chromeVisible = true;
      _miniSheet = _MiniSheet.none;
      _showSpeedPopover = false;
      _rearmAutoHide();
    }
    _syncEpisodeGroup();
  }

  void _syncEpisodeGroup() {
    final g = widget.ctrl.activeEpisodeIndex ~/ _epGroupSize;
    if (g != _epGroupIndex && _miniSheet == _MiniSheet.none) {
      _epGroupIndex = g;
      _miniEpGroup = g;
    }
  }

  @override
  void dispose() {
    _hideChromeTimer?.cancel();
    _osdTimer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  void _flashChrome() {
    if (!_chromeVisible) setState(() => _chromeVisible = true);
    _rearmAutoHide();
  }

  void _rearmAutoHide() {
    _hideChromeTimer?.cancel();
    _hideChromeTimer = Timer(const Duration(milliseconds: 3400), () {
      if (!mounted) return;
      final playing = widget.ctrl.videoPlayer.state.playing;
      if (playing && !_scrubbing && !_showSpeedPopover && _miniSheet == _MiniSheet.none) {
        setState(() => _chromeVisible = false);
      }
    });
  }

  void _showOsd(String text) {
    _osdTimer?.cancel();
    setState(() => _osdText = text);
    _osdTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _osdText = null);
    });
  }

  void _handleWheelEpisodeSwitch(PointerScrollEvent sig) {
    final now = DateTime.now();
    if (now.difference(_lastWheelSwitch).inMilliseconds < 650) return;
    if (sig.scrollDelta.dy > 42) {
      _lastWheelSwitch = now;
      _stepEpisode(1);
    } else if (sig.scrollDelta.dy < -42) {
      _lastWheelSwitch = now;
      _stepEpisode(-1);
    }
  }

  void _stepEpisode(int delta) {
    final ctrl = widget.ctrl;
    final eps = ctrl.activeDetail?.lines.elementAtOrNull(ctrl.activeLineIndex)?.episodes ?? const [];
    if (eps.isEmpty) return;
    final next = ctrl.activeEpisodeIndex + delta;
    if (next < 0) {
      _showOsd('已经是第 1 集');
      return;
    }
    if (next >= eps.length) {
      _showOsd('已经是最后一集');
      return;
    }
    _showOsd('切换至 ${eps[next].name}');
    ctrl.playEpisode(ctrl.activeLineIndex, next);
  }

  void _seekRelative(int seconds) {
    if (widget.ctrl.isPlayingLive) return;
    final p = widget.ctrl.videoPlayer;
    final cur = p.state.position;
    final dur = p.state.duration;
    final target = cur + Duration(seconds: seconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : (dur > Duration.zero && target > dur ? dur : target);
    p.seek(clamped);
    _showOsd(seconds > 0 ? '快进 ${seconds}s' : '快退 ${-seconds}s');
    _flashChrome();
  }

  void _startHold2x() {
    if (widget.ctrl.isPlayingLive) return;
    _savedRateBeforeHold = widget.ctrl.playbackSpeed;
    _longPressSpeedActive = true;
    widget.ctrl.videoPlayer.setRate(2.0);
    setState(() {});
  }

  void _endHold2x() {
    if (!_longPressSpeedActive) return;
    _longPressSpeedActive = false;
    widget.ctrl.videoPlayer.setRate(widget.ctrl.isPlayingLive ? 1.0 : _savedRateBeforeHold);
    setState(() {});
  }

  IconData _volumeIcon(double vol, bool muted) {
    if (muted || vol <= 0.001) return Icons.volume_off_rounded;
    if (vol < 0.5) return Icons.volume_down_rounded;
    return Icons.volume_up_rounded;
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final ctrl = widget.ctrl;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space) {
      ctrl.videoPlayer.playOrPause();
      _showOsd(ctrl.videoPlayer.state.playing ? '已暂停' : '继续播放');
      _flashChrome();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (ctrl.isPlayingLive) return KeyEventResult.handled;
      _seekRelative(5);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      if (ctrl.isPlayingLive) return KeyEventResult.handled;
      _seekRelative(-5);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _stepEpisode(-1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowDown) {
      _stepEpisode(1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.bracketRight) {
      if (ctrl.isPlayingLive) return KeyEventResult.handled;
      final idx = _speeds.indexWhere((s) => s > ctrl.playbackSpeed + 0.01);
      if (idx != -1) {
        ctrl.setPlaybackSpeed(_speeds[idx]);
        _showOsd('倍速 ${_fmtRate(_speeds[idx])}');
      }
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.bracketLeft) {
      if (ctrl.isPlayingLive) return KeyEventResult.handled;
      final idx = _speeds.lastIndexWhere((s) => s < ctrl.playbackSpeed - 0.01);
      if (idx != -1) {
        ctrl.setPlaybackSpeed(_speeds[idx]);
        _showOsd('倍速 ${_fmtRate(_speeds[idx])}');
      }
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyM) {
      ctrl.toggleVideoMute();
      _showOsd(ctrl.videoMuted ? '已静音' : '音量 ${(ctrl.effectiveVideoVolume * 100).round()}%');
      _flashChrome();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.equal || key == LogicalKeyboardKey.numpadAdd) {
      ctrl.stepVideoVolume(0.05);
      _showOsd('音量 ${(ctrl.effectiveVideoVolume * 100).round()}%');
      _flashChrome();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.minus || key == LogicalKeyboardKey.numpadSubtract) {
      ctrl.stepVideoVolume(-0.05);
      _showOsd(ctrl.videoMuted ? '已静音' : '音量 ${(ctrl.effectiveVideoVolume * 100).round()}%');
      _flashChrome();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyD) {
      final next = !ctrl.settings.danmakuEnabled;
      ctrl.updateSettings(ctrl.settings.copyWith(danmakuEnabled: next));
      _showOsd(next ? '弹幕已开启' : '弹幕已关闭');
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.f11) {
      final entering = !ctrl.windowFullScreen;
      ctrl.togglePlayerFullScreen();
      _showOsd(entering ? '全屏播放' : '已退出全屏');
      _flashChrome();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyP) {
      if (ctrl.miniDramaWindowMode) {
        ctrl.toggleMiniDramaWindow();
      } else {
        ctrl.popOutFloatingVideo();
      }
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.escape) {
      if (_miniSheet != _MiniSheet.none) {
        setState(() => _miniSheet = _MiniSheet.none);
        return KeyEventResult.handled;
      }
      if (ctrl.windowFullScreen) {
        ctrl.togglePlayerFullScreen(false);
        _showOsd('已退出全屏');
        _flashChrome();
        return KeyEventResult.handled;
      }
      if (ctrl.miniDramaWindowMode) {
        ctrl.toggleMiniDramaWindow();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    return IdjThemeScope(
      colors: IdjColors.darkPalette,
      child: Builder(
        builder: (context) {
          final c = context.idj;
          if (ctrl.miniDramaWindowMode) {
            return Focus(
              focusNode: _focusNode,
              onKeyEvent: _handleKey,
              child: _buildMiniMobileStyleWindow(context, c, ctrl),
            );
          }
          if (ctrl.windowFullScreen) {
            return Focus(
              focusNode: _focusNode,
              onKeyEvent: _handleKey,
              child: ColoredBox(
                color: Colors.black,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _buildDesktopVideoStage(c, ctrl),
                    if (ctrl.playerDrawerOpen)
                      Positioned(
                        top: 56,
                        bottom: 78,
                        right: 16,
                        width: 316,
                        child: _buildRightDrawer(c, ctrl),
                      ),
                  ],
                ),
              ),
            );
          }
          return Focus(
            focusNode: _focusNode,
            onKeyEvent: _handleKey,
            child: Container(
              color: c.bg,
              padding: EdgeInsets.fromLTRB(22, Platform.isMacOS ? 12 : 14, 22, 12),
              child: Column(
                children: [
                  _buildDesktopTopBar(c, ctrl),
                  const SizedBox(height: 10),
                  Expanded(
                    child: Row(
                      children: [
                        Expanded(child: _buildDesktopVideoStage(c, ctrl)),
                        if (ctrl.playerDrawerOpen) ...[
                          const SizedBox(width: 14),
                          SizedBox(width: 316, child: _buildRightDrawer(c, ctrl)),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  _buildShortcutFooter(c),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ==================== 1. Desktop Full Player Top Bar ====================

  Widget _buildDesktopTopBar(IdjColors c, AppController ctrl) {
    final detail = ctrl.activeDetail;
    final eps = detail?.lines.elementAtOrNull(ctrl.activeLineIndex)?.episodes ?? const [];
    final epName = eps.elementAtOrNull(ctrl.activeEpisodeIndex)?.name ?? '';
    final isFav = detail != null && ctrl.isFavorited(detail.sid);

    return SizedBox(
      height: 40,
      child: Stack(
        fit: StackFit.expand,
        children: [
          WindowDragSurface(ctrl: ctrl),
          Padding(
            padding: EdgeInsets.only(left: Platform.isMacOS ? 62 : 0),
            child: Row(
              children: [
            YMControlSurface(
              radius: 999,
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 13),
              onTap: ctrl.closePlayer,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.chevron_left_rounded, color: c.text, size: 18),
                  const SizedBox(width: 2),
                  Text('返回', style: TextStyle(color: c.text, fontSize: 13, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      detail != null ? '${detail.title}  $epName' : (ctrl.activeLiveChannelTitle ?? '播放中'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.text, fontSize: 15.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (eps.length > 1) ...[
                    const SizedBox(width: 8),
                    Text(
                      '${ctrl.activeEpisodeIndex + 1}/${eps.length}',
                      style: TextStyle(color: c.secondary, fontSize: 12, fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback),
                    ),
                  ],
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: c.accentWarm.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: c.accentWarm.withValues(alpha: 0.35)),
                    ),
                    child: Text(
                      (ctrl.usingSoftwareFallback || !ctrl.settings.hardwareDecode)
                          ? 'libmpv 软解'
                          : 'libmpv 硬解',
                      style: TextStyle(color: c.accentWarm, fontSize: 11, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
            if (detail != null) ...[
              YMControlSurface(
                circle: true,
                width: 34,
                height: 34,
                tooltip: isFav ? '取消收藏' : '加入收藏',
                onTap: () => ctrl.toggleFavorite(detail),
                child: Icon(
                  isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                  size: 16,
                  color: isFav ? c.favorite : c.text,
                ),
              ),
              const SizedBox(width: 8),
            ],
            YMSegmentedTabs(
              labels: const ['16:9 影院', '9:16 竖屏'],
              selectedIndex: ctrl.verticalDramaMode ? 1 : 0,
              onChanged: (i) => ctrl.toggleVerticalDramaMode(i == 1),
            ),
            const SizedBox(width: 8),
            YMControlSurface(
              radius: 999,
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              tooltip: '弹出独立悬浮窗：边看边找剧，支持全屏/游戏置顶 (P)',
              onTap: ctrl.popOutFloatingVideo,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.picture_in_picture_alt_rounded, size: 15, color: c.accent),
                  const SizedBox(width: 5),
                  Text('独立悬浮窗', style: TextStyle(color: c.text, fontSize: 12.5, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            YMControlSurface(
              radius: 999,
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              onTap: ctrl.togglePlayerDrawer,
              child: Center(
                widthFactor: 1.0,
                child: Text(
                  ctrl.playerDrawerOpen ? '收起侧栏' : '选集',
                  style: TextStyle(color: c.text, fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
            ),
            const SizedBox(width: 8),
            YMControlSurface(
              circle: true,
              width: 34,
              height: 34,
              tooltip: '全屏播放 (F / F11 / 双击画面)',
              onTap: () {
                ctrl.togglePlayerFullScreen(true);
                _showOsd('全屏播放');
                _flashChrome();
              },
              child: Icon(Icons.fullscreen_rounded, size: 18, color: c.text),
            ),
            if (!Platform.isMacOS) ...[
              const SizedBox(width: 10),
              WindowCaptionButtons(ctrl: ctrl, onMedia: true),
            ],
          ],
        ),
      ),
        ],
      ),
    );
  }

  // ==================== 2. Desktop Video Stage (Mobile Center & Bottom Controls) ====================

  Widget _buildDesktopVideoStage(IdjColors c, AppController ctrl) {
    final eps = ctrl.activeDetail?.lines.elementAtOrNull(ctrl.activeLineIndex)?.episodes ?? const [];
    final hasPrev = ctrl.activeEpisodeIndex > 0;
    final hasNext = ctrl.activeEpisodeIndex + 1 < eps.length;

    return MouseRegion(
      onHover: (_) => _flashChrome(),
      onEnter: (_) => _flashChrome(),
      child: Listener(
        onPointerSignal: (sig) {
          if (ctrl.verticalDramaMode && sig is PointerScrollEvent) {
            _handleWheelEpisodeSwitch(sig);
          }
        },
        child: ClipRRect(
          borderRadius: ctrl.windowFullScreen ? BorderRadius.zero : BorderRadius.circular(18),
          child: Container(
            color: Colors.black,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (ctrl.verticalDramaMode && (ctrl.activeDetail?.cover.isNotEmpty ?? false))
                  Opacity(
                    opacity: 0.24,
                    child: ImageFiltered(
                      imageFilter: ImageFilter.blur(sigmaX: 48, sigmaY: 48),
                      child: Image.network(
                        ctrl.activeDetail!.cover,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                    ),
                  ),

                // Gesture layer over video: tap = toggle chrome, double-tap = play/pause, long-press = 2.0x!
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (_showSpeedPopover) {
                      setState(() => _showSpeedPopover = false);
                    } else {
                      setState(() => _chromeVisible = !_chromeVisible);
                      if (_chromeVisible) _rearmAutoHide();
                    }
                  },
                  onDoubleTap: () {
                    final entering = !ctrl.windowFullScreen;
                    ctrl.togglePlayerFullScreen();
                    _showOsd(entering ? '全屏播放' : '已退出全屏');
                    _flashChrome();
                  },
                  onLongPressStart: (_) => _startHold2x(),
                  onLongPressEnd: (_) => _endHold2x(),
                  child: Center(
                    child: ctrl.verticalDramaMode
                        ? AspectRatio(
                            aspectRatio: 9 / 16,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(14),
                              child: Video(
                                key: const ValueKey('idj_video_surface'),
                                controller: ctrl.videoController,
                                controls: NoVideoControls,
                              ),
                            ),
                          )
                        : Video(
                            key: const ValueKey('idj_video_surface'),
                            controller: ctrl.videoController,
                            controls: NoVideoControls,
                          ),
                  ),
                ),

                // Opaque First-Frame Anti-Residue Curtain: completely masks any retained GPU frame
                // from the previous drama/episode until the new stream decodes its first real frame!
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: ctrl.videoFirstFrameReady && !ctrl.loadingPlayer,
                    child: AnimatedOpacity(
                      opacity: (!ctrl.videoFirstFrameReady || ctrl.loadingPlayer) && ctrl.playerError == null
                          ? 1.0
                          : 0.0,
                      duration: ctrl.videoFirstFrameReady
                          ? const Duration(milliseconds: 220)
                          : Duration.zero,
                      child: Container(
                        color: const Color(0xFF0A0A0C),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (ctrl.activeDetail?.cover.isNotEmpty ?? false)
                              Opacity(
                                opacity: 0.30,
                                child: ImageFiltered(
                                  imageFilter: ImageFilter.blur(sigmaX: 36, sigmaY: 36),
                                  child: Image.network(
                                    ctrl.activeDetail!.cover,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                                  ),
                                ),
                              ),
                            const Center(child: YMVideoBufferingBadge()),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                // Smooth 120fps Collision-Free Danmaku Layer (full stage width, zero edge clamping!)
                if (ctrl.settings.danmakuEnabled &&
                    ctrl.videoFirstFrameReady &&
                    (ctrl.activePlayResult?.danmaku.isNotEmpty ?? false))
                  Positioned.fill(
                    child: LayoutBuilder(
                      builder: (_, stageBox) {
                        final areaH = (stageBox.maxHeight * ctrl.settings.danmakuTopRatio).clamp(96.0, 280.0);
                        final areaW = ctrl.verticalDramaMode
                            ? (stageBox.maxHeight * 9 / 16).clamp(240.0, stageBox.maxWidth)
                            : stageBox.maxWidth;
                        return Align(
                          alignment: Alignment.topCenter,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: ClipRect(
                              child: SizedBox(
                                width: areaW,
                                height: areaH,
                                child: DanmakuOverlay(
                                  items: ctrl.activePlayResult!.danmaku,
                                  player: ctrl.videoPlayer,
                                  opacity: ctrl.settings.danmakuOpacity,
                                  fontSize: ctrl.settings.danmakuFontSize,
                                  topAreaRatio: ctrl.settings.danmakuTopRatio,
                                  fontPreset: ctrl.settings.fontPreset,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),

                // Long-press 2.0x indicator or transient OSD pill
                if (_longPressSpeedActive || _osdText != null)
                  Positioned(
                    top: 22,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: c.accent.withValues(alpha: 0.45)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_longPressSpeedActive) ...[
                                Icon(Icons.fast_forward_rounded, color: c.accent, size: 15),
                                const SizedBox(width: 6),
                              ],
                              Text(
                                _longPressSpeedActive ? '2.0× 倍速播放中' : _osdText!,
                                style: TextStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // Mobile-style Center Controls (`⟲10 · ▶/⏸ · ⟳10`)
                if (ctrl.videoFirstFrameReady && !ctrl.loadingPlayer && ctrl.playerError == null)
                  Positioned.fill(
                    child: IgnorePointer(
                      ignoring: !_chromeVisible,
                      child: AnimatedOpacity(
                        opacity: _chromeVisible ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 180),
                        child: Center(
                          child: _buildCenterControls(c, ctrl, compact: false),
                        ),
                      ),
                    ),
                  ),

                // Mid-playback network rebuffering pill (after first frame is already shown)
                if (ctrl.videoFirstFrameReady && ctrl.playerBuffering && !ctrl.loadingPlayer && ctrl.playerError == null)
                  const Center(child: YMVideoBufferingBadge(compact: true)),
                if (ctrl.playerError != null)
                  Center(
                    child: YMDockSurface(
                      radius: 18,
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.error_outline_rounded, color: c.danger, size: 28),
                          const SizedBox(height: 8),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 420),
                            child: Text(
                              ctrl.playerError!,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: c.text, fontSize: 13.5),
                            ),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              YMControlSurface(
                                radius: 999,
                                focused: true,
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                                onTap: () => ctrl.retryPlayback(),
                                child: Text('重试播放', style: TextStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w700)),
                              ),
                              const SizedBox(width: 8),
                              YMControlSurface(
                                radius: 999,
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                                onTap: () => ctrl.retryPlayback(forceSoftware: true),
                                child: Text('切软解重试', style: TextStyle(color: c.text, fontSize: 12.5, fontWeight: FontWeight.w600)),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),

                // Speed Popover anchored above bottom bar
                if (_showSpeedPopover && !ctrl.isPlayingLive)
                  Positioned(
                    right: 20,
                    bottom: 84,
                    child: YMDockSurface(
                      radius: 16,
                      padding: const EdgeInsets.all(8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: _speeds.map((sp) {
                          final on = (ctrl.playbackSpeed - sp).abs() < 0.01;
                          return Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            child: YMControlSurface(
                              radius: 10,
                              focused: on,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              onTap: () {
                                ctrl.setPlaybackSpeed(sp);
                                setState(() => _showSpeedPopover = false);
                                _showOsd('倍速 ${_fmtRate(sp)}');
                              },
                              child: Text(
                                _fmtRate(sp),
                                style: TextStyle(
                                  color: on ? c.accent : c.text,
                                  fontSize: 12.5,
                                  fontWeight: on ? FontWeight.w800 : FontWeight.w500,
                                  fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback,
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ),

                // Fullscreen Top Overlay Bar (auto-hides with _chromeVisible)
                if (ctrl.windowFullScreen)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      ignoring: !_chromeVisible,
                      child: AnimatedOpacity(
                        opacity: _chromeVisible ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 200),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.black.withValues(alpha: 0.82), Colors.transparent],
                            ),
                          ),
                          child: Row(
                            children: [
                              _DockPill(
                                icon: Icons.fullscreen_exit_rounded,
                                label: '退出全屏',
                                active: false,
                                onTap: () {
                                  ctrl.togglePlayerFullScreen(false);
                                  _flashChrome();
                                },
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Text(
                                  ctrl.activeDetail != null
                                      ? '${ctrl.activeDetail!.title}  ${eps.elementAtOrNull(ctrl.activeEpisodeIndex)?.name ?? ''}'
                                      : (ctrl.activeLiveChannelTitle ?? '全屏播放'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                                ),
                              ),
                              YMSegmentedTabs(
                                labels: const ['16:9 影院', '9:16 竖屏'],
                                selectedIndex: ctrl.verticalDramaMode ? 1 : 0,
                                onChanged: (i) {
                                  ctrl.toggleVerticalDramaMode(i == 1);
                                  _flashChrome();
                                },
                              ),
                              const SizedBox(width: 10),
                              _DockPill(
                                icon: Icons.playlist_play_rounded,
                                label: ctrl.playerDrawerOpen ? '收起选集' : '选集',
                                active: ctrl.playerDrawerOpen,
                                onTap: () {
                                  ctrl.togglePlayerDrawer();
                                  _flashChrome();
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // Bottom Gradient + Mobile-Parity Timeline & Action Bar
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    ignoring: !_chromeVisible,
                    child: AnimatedOpacity(
                      opacity: _chromeVisible ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(18, 28, 18, 12),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, Colors.black.withValues(alpha: 0.86)],
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildTimeline(c, ctrl),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                if (hasPrev)
                                  _CircleGlassIcon(
                                    icon: Icons.skip_previous_rounded,
                                    tooltip: '上一集',
                                    onTap: () => _stepEpisode(-1),
                                  ),
                                if (hasPrev) const SizedBox(width: 6),
                                StreamBuilder<bool>(
                                  stream: ctrl.videoPlayer.stream.playing,
                                  initialData: ctrl.videoPlayer.state.playing,
                                  builder: (_, snap) {
                                    final playing = snap.data == true;
                                    return _CircleGlassIcon(
                                      icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                      size: 38,
                                      iconSize: 20,
                                      onTap: () {
                                        ctrl.videoPlayer.playOrPause();
                                        _flashChrome();
                                      },
                                    );
                                  },
                                ),
                                if (hasNext) const SizedBox(width: 6),
                                if (hasNext)
                                  _CircleGlassIcon(
                                    icon: Icons.skip_next_rounded,
                                    tooltip: '下一集',
                                    onTap: () => _stepEpisode(1),
                                  ),
                                const SizedBox(width: 12),
                                _buildTimeText(ctrl),
                                const Spacer(),
                                Builder(
                                  builder: (_) {
                                    final vol = ctrl.effectiveVideoVolume;
                                    final muted = ctrl.videoMuted || vol <= 0.001;
                                    final pct = (vol * 100).round();
                                    return Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        _CircleGlassIcon(
                                          icon: _volumeIcon(vol, muted),
                                          size: 34,
                                          iconSize: 16,
                                          accent: muted,
                                          tooltip: muted ? '取消静音 (M)' : '静音 (M)',
                                          onTap: () {
                                            ctrl.toggleVideoMute();
                                            _showOsd(ctrl.videoMuted
                                                ? '已静音'
                                                : '音量 ${(ctrl.effectiveVideoVolume * 100).round()}%');
                                            _flashChrome();
                                          },
                                        ),
                                        const SizedBox(width: 4),
                                        SizedBox(
                                          width: 84,
                                          child: SliderTheme(
                                            data: SliderThemeData(
                                              trackHeight: 3,
                                              activeTrackColor: c.accent,
                                              inactiveTrackColor: Colors.white.withValues(alpha: 0.24),
                                              thumbColor: Colors.white,
                                              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
                                              overlayShape: const RoundSliderOverlayShape(overlayRadius: 11),
                                            ),
                                            child: Slider(
                                              value: vol,
                                              onChanged: (v) {
                                                ctrl.setVideoVolume(v);
                                                _flashChrome();
                                              },
                                              onChangeEnd: (v) {
                                                ctrl.setVideoVolume(v, persist: true);
                                                _showOsd(ctrl.videoMuted
                                                    ? '已静音'
                                                    : '音量 ${(ctrl.effectiveVideoVolume * 100).round()}%');
                                              },
                                            ),
                                          ),
                                        ),
                                        SizedBox(
                                          width: 34,
                                          child: Text(
                                            '$pct%',
                                            textAlign: TextAlign.right,
                                            style: const TextStyle(
                                              color: Colors.white70,
                                              fontSize: 11,
                                              fontFamily: IdjFonts.mono,
                                              fontFamilyFallback: IdjFonts.monoFallback,
                                            ),
                                          ),
                                        ),
                                      ],
                                    );
                                  },
                                ),
                                if (!ctrl.isPlayingLive) ...[
                                  const SizedBox(width: 8),
                                  _DockPill(
                                    label: _fmtRate(ctrl.playbackSpeed),
                                    active: (ctrl.playbackSpeed - 1.0).abs() > 0.01 || _showSpeedPopover,
                                    onTap: () => setState(() => _showSpeedPopover = !_showSpeedPopover),
                                  ),
                                ],
                                const SizedBox(width: 8),
                                _DockPill(
                                  icon: Icons.subtitles_outlined,
                                  label: ctrl.settings.danmakuEnabled ? '弹幕 开' : '弹幕 关',
                                  active: ctrl.settings.danmakuEnabled,
                                  onTap: () {
                                    final next = !ctrl.settings.danmakuEnabled;
                                    ctrl.updateSettings(ctrl.settings.copyWith(danmakuEnabled: next));
                                    _flashChrome();
                                  },
                                ),
                                const SizedBox(width: 8),
                                _CircleGlassIcon(
                                  icon: ctrl.windowFullScreen
                                      ? Icons.fullscreen_exit_rounded
                                      : Icons.fullscreen_rounded,
                                  size: 34,
                                  iconSize: 18,
                                  accent: ctrl.windowFullScreen,
                                  tooltip: ctrl.windowFullScreen ? '退出全屏 (F / Esc)' : '全屏播放 (F / F11)',
                                  onTap: () {
                                    final entering = !ctrl.windowFullScreen;
                                    ctrl.togglePlayerFullScreen();
                                    _showOsd(entering ? '全屏播放' : '已退出全屏');
                                    _flashChrome();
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
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ==================== 3. Mobile-Parity 9:16 Mini Window (STV VerticalPlayerView 1:1!) ====================

  Widget _buildMiniMobileStyleWindow(BuildContext context, IdjColors c, AppController ctrl) {
    final detail = ctrl.activeDetail;
    final eps = detail?.lines.elementAtOrNull(ctrl.activeLineIndex)?.episodes ?? const [];
    final epNum = ctrl.activeEpisodeIndex + 1;
    final epBadge = eps.length > 1 ? '第 $epNum/${eps.length} 集' : '选集';
    final isFav = detail != null && ctrl.isFavorited(detail.sid);
    final hasPrev = ctrl.activeEpisodeIndex > 0;
    final hasNext = ctrl.activeEpisodeIndex + 1 < eps.length;
    final chrome = _chromeVisible || _miniSheet != _MiniSheet.none || !ctrl.videoPlayer.state.playing;

    return MouseRegion(
      onHover: (_) => _flashChrome(),
      onEnter: (_) => _flashChrome(),
      child: Listener(
        onPointerSignal: (sig) {
          if (sig is PointerScrollEvent && _miniSheet == _MiniSheet.none) {
            _handleWheelEpisodeSwitch(sig);
          }
        },
        child: Container(
          color: Colors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1) Full-bleed Video + Mobile Touch Gestures (tap chrome, double-tap play/pause, long-press 2x!)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (_miniSheet != _MiniSheet.none) {
                    setState(() => _miniSheet = _MiniSheet.none);
                  } else {
                    setState(() => _chromeVisible = !_chromeVisible);
                    if (_chromeVisible) _rearmAutoHide();
                  }
                },
                onDoubleTap: () {
                  ctrl.videoPlayer.playOrPause();
                  _showOsd(ctrl.videoPlayer.state.playing ? '已暂停' : '继续播放');
                  _flashChrome();
                },
                onLongPressStart: (_) => _startHold2x(),
                onLongPressEnd: (_) => _endHold2x(),
                child: Video(
                  key: const ValueKey('idj_video_surface'),
                  controller: ctrl.videoController,
                  controls: NoVideoControls,
                  fit: BoxFit.cover,
                ),
              ),

              // 1b) Anti-Residue First-Frame Curtain in Mini Window too
              Positioned.fill(
                child: IgnorePointer(
                  ignoring: ctrl.videoFirstFrameReady && !ctrl.loadingPlayer,
                  child: AnimatedOpacity(
                    opacity: (!ctrl.videoFirstFrameReady || ctrl.loadingPlayer) && ctrl.playerError == null
                        ? 1.0
                        : 0.0,
                    duration: ctrl.videoFirstFrameReady
                        ? const Duration(milliseconds: 200)
                        : Duration.zero,
                    child: Container(
                      color: const Color(0xFF0A0A0C),
                      child: const Center(child: YMVideoBufferingBadge(compact: true)),
                    ),
                  ),
                ),
              ),

              // 2) Full-Width Collision-Free Danmaku in Mini Window (ZERO left/right edge stalling!)
              if (ctrl.settings.danmakuEnabled &&
                  ctrl.videoFirstFrameReady &&
                  (ctrl.activePlayResult?.danmaku.isNotEmpty ?? false))
                Positioned(
                  top: Platform.isMacOS ? 36 : 42,
                  left: 0,
                  right: 0,
                  height: 112,
                  child: DanmakuOverlay(
                    items: ctrl.activePlayResult!.danmaku,
                    player: ctrl.videoPlayer,
                    opacity: ctrl.settings.danmakuOpacity,
                    fontSize: ctrl.settings.danmakuFontSize,
                    topAreaRatio: ctrl.settings.danmakuTopRatio,
                    compact: true,
                    fontPreset: ctrl.settings.fontPreset,
                  ),
                ),

              // 2b) Permanent opaque top drag strip so the mini window can ALWAYS be dragged even after playback starts & HUD hides!
              Positioned(
                top: 0,
                left: Platform.isMacOS ? 74 : 0,
                right: Platform.isMacOS ? 0 : 72,
                height: 40,
                child: WindowDragSurface(ctrl: ctrl, allowDoubleClickMaximize: false),
              ),

              // 3) Top Drag-to-Move Zone + Mobile Top Bar (SAFELY BELOW macOS Traffic Lights — ZERO OVERLAP!)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  ignoring: !chrome,
                  child: AnimatedOpacity(
                    opacity: chrome ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 180),
                    child: Container(
                      padding: EdgeInsets.fromLTRB(12, Platform.isMacOS ? 42 : 12, 12, 16),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.black.withValues(alpha: 0.78), Colors.transparent],
                        ),
                      ),
                      child: SizedBox(
                        height: 36,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Positioned.fill(
                              child: WindowDragSurface(ctrl: ctrl, allowDoubleClickMaximize: false),
                            ),
                            // Dead-center drag handle pill
                            IgnorePointer(
                              child: Container(
                                width: 34,
                                height: 4,
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.30),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                            Row(
                                children: [
                                  // Mobile top-left back button (safely below traffic lights!)
                                  _CircleGlassIcon(
                                    icon: Icons.chevron_left_rounded,
                                    size: 34,
                                    iconSize: 20,
                                    tooltip: '退出播放',
                                    onTap: ctrl.closePlayer,
                                  ),
                                  const Spacer(),
                                  // Mobile PlayerIconCluster on top-right: Favorite + Quick Mute
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(alpha: 0.45),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(color: Colors.white.withValues(alpha: 0.16), width: 0.8),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (detail != null)
                                          _MiniClusterIcon(
                                            icon: isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                                            color: isFav ? c.favorite : Colors.white,
                                            tooltip: isFav ? '取消收藏' : '收藏',
                                            onTap: () => ctrl.toggleFavorite(detail),
                                          ),
                                        Builder(
                                          builder: (_) {
                                            final vol = ctrl.effectiveVideoVolume;
                                            final muted = ctrl.videoMuted || vol <= 0.001;
                                            return _MiniClusterIcon(
                                              icon: _volumeIcon(vol, muted),
                                              color: muted ? c.accent : Colors.white,
                                              tooltip: muted ? '取消静音 (M)' : '静音 (M)',
                                              onTap: () {
                                                ctrl.toggleVideoMute();
                                                _showOsd(ctrl.videoMuted
                                                    ? '已静音'
                                                    : '音量 ${(ctrl.effectiveVideoVolume * 100).round()}%');
                                              },
                                            );
                                          },
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (!Platform.isMacOS) ...[
                                    const SizedBox(width: 4),
                                    WindowCaptionButtons(ctrl: ctrl, onMedia: true, compact: true),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

              // 4) Long-press 2.0x / OSD pill
              if (_longPressSpeedActive || _osdText != null)
                Positioned(
                  top: Platform.isMacOS ? 86 : 56,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: c.accent.withValues(alpha: 0.45)),
                        ),
                        child: Text(
                          _longPressSpeedActive ? '2.0× 倍速播放中' : _osdText!,
                          style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                ),

              // 5) Mobile Center Controls (`⟲10 · ▶/⏸ · ⟳10`) — hidden while sheet is open
              if (_miniSheet == _MiniSheet.none && ctrl.videoFirstFrameReady && !ctrl.loadingPlayer && ctrl.playerError == null)
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !chrome,
                    child: AnimatedOpacity(
                      opacity: chrome ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 180),
                      child: Center(
                        child: _buildCenterControls(c, ctrl, compact: true),
                      ),
                    ),
                  ),
                ),

              if (ctrl.videoFirstFrameReady && ctrl.playerBuffering && !ctrl.loadingPlayer && ctrl.playerError == null)
                const Center(child: YMVideoBufferingBadge(compact: true)),

              // 6) Mobile `portraitControls` Bottom Stack: Title + Subline + Timeline + `PlayerPortraitDock`!
              if (_miniSheet == _MiniSheet.none)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    ignoring: !chrome,
                    child: AnimatedOpacity(
                      opacity: chrome ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 180),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(14, 34, 14, 14),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, Colors.black.withValues(alpha: 0.88)],
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Mobile Title + Subline + Prev/Next Episode Stepper
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        detail?.title ?? (ctrl.activeLiveChannelTitle ?? '正在播放'),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 16,
                                          fontWeight: FontWeight.w800,
                                          shadows: [Shadow(color: Colors.black, blurRadius: 6)],
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        eps.isNotEmpty
                                            ? '${eps.elementAtOrNull(ctrl.activeEpisodeIndex)?.name ?? "第$epNum集"} · 共${eps.length}集'
                                            : '小窗置顶放映',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(color: Colors.white.withValues(alpha: 0.68), fontSize: 11.5),
                                      ),
                                    ],
                                  ),
                                ),
                                if (hasPrev || hasNext) ...[
                                  const SizedBox(width: 8),
                                  _CircleGlassIcon(
                                    icon: Icons.keyboard_arrow_up_rounded,
                                    size: 30,
                                    iconSize: 18,
                                    tooltip: '上一集',
                                    dimmed: !hasPrev,
                                    onTap: hasPrev ? () => _stepEpisode(-1) : null,
                                  ),
                                  const SizedBox(width: 6),
                                  _CircleGlassIcon(
                                    icon: Icons.keyboard_arrow_down_rounded,
                                    size: 30,
                                    iconSize: 18,
                                    tooltip: '下一集',
                                    dimmed: !hasNext,
                                    onTap: hasNext ? () => _stepEpisode(1) : null,
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 8),

                            // Interactive Mobile Scrub Timeline + Timestamps
                            _buildTimeline(c, ctrl, showTimestampsInline: true),
                            const SizedBox(height: 8),

                            // 1:1 Mobile `PlayerPortraitDock`: Play/Pause + Episodes Capsule | Speed + Danmaku + Expand!
                            Row(
                              children: [
                                StreamBuilder<bool>(
                                  stream: ctrl.videoPlayer.stream.playing,
                                  initialData: ctrl.videoPlayer.state.playing,
                                  builder: (_, snap) {
                                    final playing = snap.data == true;
                                    return _CircleGlassIcon(
                                      icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                      size: 36,
                                      iconSize: 19,
                                      onTap: () {
                                        ctrl.videoPlayer.playOrPause();
                                        _flashChrome();
                                      },
                                    );
                                  },
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: _DockPill(
                                      icon: Icons.grid_view_rounded,
                                      label: epBadge,
                                      active: false,
                                      onTap: () => setState(() {
                                        _miniEpGroup = ctrl.activeEpisodeIndex ~/ _epGroupSize;
                                        _miniSheet = _MiniSheet.episodes;
                                      }),
                                    ),
                                  ),
                                ),
                                if (!ctrl.isPlayingLive) ...[
                                  const SizedBox(width: 6),
                                  _DockPill(
                                    label: _fmtRate(ctrl.playbackSpeed),
                                    active: (ctrl.playbackSpeed - 1.0).abs() > 0.01,
                                    onTap: () => setState(() => _miniSheet = _MiniSheet.rates),
                                  ),
                                ],
                                const SizedBox(width: 6),
                                _CircleGlassIcon(
                                  icon: ctrl.settings.danmakuEnabled
                                      ? Icons.subtitles_rounded
                                      : Icons.subtitles_off_outlined,
                                  size: 34,
                                  iconSize: 16,
                                  accent: ctrl.settings.danmakuEnabled,
                                  tooltip: ctrl.settings.danmakuEnabled ? '关闭弹幕' : '开启弹幕',
                                  onTap: () {
                                    final next = !ctrl.settings.danmakuEnabled;
                                    ctrl.updateSettings(ctrl.settings.copyWith(danmakuEnabled: next));
                                    _showOsd(next ? '弹幕：开' : '弹幕：关');
                                  },
                                ),
                                const SizedBox(width: 6),
                                _CircleGlassIcon(
                                  icon: Icons.open_in_full_rounded,
                                  size: 34,
                                  iconSize: 15,
                                  tooltip: '还原主窗',
                                  onTap: ctrl.toggleMiniDramaWindow,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

              // 7) Mobile Slide-Up Sheets inside Mini Window (`EpisodePickerSheet` / `SpeedSheet`)
              if (_miniSheet != _MiniSheet.none && !(_miniSheet == _MiniSheet.rates && ctrl.isPlayingLive))
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _buildMiniBottomSheet(c, ctrl),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMiniBottomSheet(IdjColors c, AppController ctrl) {
    final detail = ctrl.activeDetail;
    final eps = detail?.lines.elementAtOrNull(ctrl.activeLineIndex)?.episodes ?? const [];
    final groupCount = eps.isEmpty ? 0 : ((eps.length + _epGroupSize - 1) ~/ _epGroupSize);
    final safeGroup = groupCount == 0 ? 0 : _miniEpGroup.clamp(0, groupCount - 1);
    final startIdx = safeGroup * _epGroupSize;
    final endIdx = (startIdx + _epGroupSize).clamp(0, eps.length);

    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Container(
          constraints: BoxConstraints(maxHeight: _miniSheet == _MiniSheet.episodes ? 420 : 210),
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
          decoration: BoxDecoration(
            color: const Color(0xE8101014),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14), width: 0.8),
          ),
          child: _miniSheet == _MiniSheet.episodes
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text('选集 · 共 ${eps.length} 集',
                            style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800)),
                        const Spacer(),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: () => setState(() => _miniSheet = _MiniSheet.none),
                          icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 18),
                        ),
                      ],
                    ),
                    if (groupCount > 1) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 30,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: groupCount,
                          separatorBuilder: (_, _) => const SizedBox(width: 6),
                          itemBuilder: (_, g) {
                            final lo = g * _epGroupSize + 1;
                            final hi = ((g + 1) * _epGroupSize).clamp(1, eps.length);
                            final on = g == safeGroup;
                            return GestureDetector(
                              onTap: () => setState(() => _miniEpGroup = g),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                                decoration: BoxDecoration(
                                  color: on ? Colors.white.withValues(alpha: 0.18) : Colors.white.withValues(alpha: 0.06),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '$lo-$hi',
                                  style: TextStyle(
                                    color: on ? c.accent : Colors.white70,
                                    fontSize: 12,
                                    fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                                    fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Flexible(
                      child: GridView.builder(
                        shrinkWrap: true,
                        itemCount: endIdx - startIdx,
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 5,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                          childAspectRatio: 1.45,
                        ),
                        itemBuilder: (_, offset) {
                          final idx = startIdx + offset;
                          final on = idx == ctrl.activeEpisodeIndex;
                          return MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () {
                                setState(() => _miniSheet = _MiniSheet.none);
                                ctrl.playEpisode(ctrl.activeLineIndex, idx);
                              },
                              child: Container(
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: on ? c.accent.withValues(alpha: 0.22) : Colors.white.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(10),
                                  border: on ? Border.all(color: c.accent, width: 1) : null,
                                ),
                                child: Text(
                                  '${idx + 1}',
                                  style: TextStyle(
                                    color: on ? c.accent : Colors.white,
                                    fontSize: 13,
                                    fontWeight: on ? FontWeight.w800 : FontWeight.w500,
                                    fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback,
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Text('播放倍速',
                            style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800)),
                        const Spacer(),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: () => setState(() => _miniSheet = _MiniSheet.none),
                          icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 18),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _speeds.map((sp) {
                        final on = (ctrl.playbackSpeed - sp).abs() < 0.01;
                        return MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () {
                              ctrl.setPlaybackSpeed(sp);
                              setState(() => _miniSheet = _MiniSheet.none);
                              _showOsd('倍速 ${_fmtRate(sp)}');
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                              decoration: BoxDecoration(
                                color: on ? c.accent.withValues(alpha: 0.22) : Colors.white.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(12),
                                border: on ? Border.all(color: c.accent) : null,
                              ),
                              child: Text(
                                _fmtRate(sp),
                                style: TextStyle(
                                  color: on ? c.accent : Colors.white,
                                  fontSize: 13.5,
                                  fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                                  fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback,
                                ),
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  // ==================== Shared Mobile-Style Center Controls & Timeline ====================

  Widget _buildCenterControls(IdjColors c, AppController ctrl, {required bool compact}) {
    final playSize = compact ? 56.0 : 68.0;
    final skipSize = compact ? 42.0 : 48.0;
    final gap = compact ? 22.0 : 36.0;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!ctrl.isPlayingLive) ...[
          _CircleGlassIcon(
            icon: Icons.replay_10_rounded,
            size: skipSize,
            iconSize: compact ? 21 : 24,
            tooltip: '快退 10 秒',
            onTap: () => _seekRelative(-10),
          ),
          SizedBox(width: gap),
        ],
        StreamBuilder<bool>(
          stream: ctrl.videoPlayer.stream.playing,
          initialData: ctrl.videoPlayer.state.playing,
          builder: (_, snap) {
            final playing = snap.data == true;
            return _CircleGlassIcon(
              icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: playSize,
              iconSize: compact ? 28 : 34,
              onTap: () {
                ctrl.videoPlayer.playOrPause();
                _flashChrome();
              },
            );
          },
        ),
        if (!ctrl.isPlayingLive) ...[
          SizedBox(width: gap),
          _CircleGlassIcon(
            icon: Icons.forward_10_rounded,
            size: skipSize,
            iconSize: compact ? 21 : 24,
            tooltip: '快进 10 秒',
            onTap: () => _seekRelative(10),
          ),
        ],
      ],
    );
  }

  Widget _buildTimeline(IdjColors c, AppController ctrl, {bool showTimestampsInline = false}) {
    if (ctrl.isPlayingLive) return const SizedBox.shrink();
    return StreamBuilder<Duration>(
      stream: ctrl.videoPlayer.stream.position,
      initialData: ctrl.videoPlayer.state.position,
      builder: (_, posSnap) {
        final pos = posSnap.data ?? Duration.zero;
        final dur = ctrl.videoPlayer.state.duration;
        final maxMs = dur.inMilliseconds > 0 ? dur.inMilliseconds.toDouble() : 1.0;
        final liveFrac = (pos.inMilliseconds / maxMs).clamp(0.0, 1.0);
        final shownFrac = _scrubbing ? _scrubFraction : liveFrac;
        final shownPos = _scrubbing ? Duration(milliseconds: (_scrubFraction * maxMs).round()) : pos;

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SliderTheme(
              data: SliderThemeData(
                trackHeight: _scrubbing ? 5 : 3,
                activeTrackColor: c.accent,
                inactiveTrackColor: Colors.white.withValues(alpha: 0.24),
                thumbColor: Colors.white,
                thumbShape: RoundSliderThumbShape(enabledThumbRadius: _scrubbing ? 7 : 5),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              ),
              child: Slider(
                value: shownFrac,
                onChangeStart: (v) {
                  _hideChromeTimer?.cancel();
                  setState(() {
                    _scrubbing = true;
                    _scrubFraction = v;
                  });
                },
                onChanged: (v) => setState(() => _scrubFraction = v),
                onChangeEnd: (v) {
                  final target = Duration(milliseconds: (v * maxMs).round());
                  ctrl.videoPlayer.seek(target);
                  setState(() => _scrubbing = false);
                  _rearmAutoHide();
                },
              ),
            ),
            if (showTimestampsInline)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(_fmtDur(shownPos),
                        style: const TextStyle(color: Colors.white70, fontSize: 10.5, fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback)),
                    Text(_fmtDur(dur),
                        style: const TextStyle(color: Colors.white54, fontSize: 10.5, fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback)),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildTimeText(AppController ctrl) {
    if (ctrl.isPlayingLive) {
      return const Text(
        'LIVE',
        style: TextStyle(
          color: Color(0xFFC8F542),
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 1.0,
          fontFamily: IdjFonts.mono,
          fontFamilyFallback: IdjFonts.monoFallback,
        ),
      );
    }
    return StreamBuilder<Duration>(
      stream: ctrl.videoPlayer.stream.position,
      initialData: ctrl.videoPlayer.state.position,
      builder: (_, snap) {
        final pos = snap.data ?? Duration.zero;
        final dur = ctrl.videoPlayer.state.duration;
        return Text(
          '${_fmtDur(pos)} / ${_fmtDur(dur)}',
          style: const TextStyle(color: Colors.white70, fontSize: 12, fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback),
        );
      },
    );
  }

  // ==================== 4. Desktop Right Drawer (Grouped Episodes / Quality / Danmaku) ====================

  Widget _buildRightDrawer(IdjColors c, AppController ctrl) {
    return YMDockSurface(
      radius: 18,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: YMSegmentedTabs(
              labels: const ['选集', '画质', '弹幕'],
              selectedIndex: _drawerTab,
              onChanged: (i) => setState(() => _drawerTab = i),
            ),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: switch (_drawerTab) {
              0 => _buildEpisodesTab(c, ctrl),
              1 => _buildQualityTab(c, ctrl),
              _ => _buildDanmakuTab(c, ctrl),
            },
          ),
        ],
      ),
    );
  }

  Widget _buildEpisodesTab(IdjColors c, AppController ctrl) {
    final detail = ctrl.activeDetail;
    if (detail == null || detail.lines.isEmpty) {
      return Center(child: Text('暂无剧集列表', style: TextStyle(color: c.secondary, fontSize: 13)));
    }
    final line = detail.lines[ctrl.activeLineIndex.clamp(0, detail.lines.length - 1)];
    final eps = line.episodes;
    final groupCount = (eps.length + _epGroupSize - 1) ~/ _epGroupSize;
    final safeGroup = groupCount == 0 ? 0 : _epGroupIndex.clamp(0, groupCount - 1);
    final startIdx = safeGroup * _epGroupSize;
    final endIdx = (startIdx + _epGroupSize).clamp(0, eps.length);

    return ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        if (detail.lines.length > 1) ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: List.generate(detail.lines.length, (i) {
              final on = i == ctrl.activeLineIndex;
              return YMControlSurface(
                radius: 999,
                focused: on,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                onTap: () => ctrl.playEpisode(i, ctrl.activeEpisodeIndex),
                child: Text(detail.lines[i].name, style: TextStyle(color: on ? c.accent : c.secondary, fontSize: 12)),
              );
            }),
          ),
          const SizedBox(height: 12),
        ],
        Row(
          children: [
            Text('共 ${eps.length} 集', style: TextStyle(color: c.secondary, fontSize: 12.5)),
            const Spacer(),
            Text('第 ${ctrl.activeEpisodeIndex + 1} 集',
                style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700, fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback)),
          ],
        ),
        if (groupCount > 1) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 30,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: groupCount,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, g) {
                final lo = g * _epGroupSize + 1;
                final hi = ((g + 1) * _epGroupSize).clamp(1, eps.length);
                final on = g == safeGroup;
                return YMControlSurface(
                  radius: 999,
                  focused: on,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  onTap: () => setState(() => _epGroupIndex = g),
                  child: Text(
                    '$lo-$hi',
                    style: TextStyle(
                      color: on ? c.accent : c.secondary,
                      fontSize: 11.5,
                      fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback,
                      fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
        const SizedBox(height: 12),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: endIdx - startIdx,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 4,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
            childAspectRatio: 1.55,
          ),
          itemBuilder: (_, offset) {
            final idx = startIdx + offset;
            final on = idx == ctrl.activeEpisodeIndex;
            final prebuffered = ctrl.prebufferedEpisodeKeys
                .contains('${detail.sid}:${ctrl.activeLineIndex}:$idx');
            return MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => ctrl.playEpisode(ctrl.activeLineIndex, idx),
                child: Stack(
                  children: [
                    Container(
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: on ? c.accent : Colors.white.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '${idx + 1}',
                        style: IdjFonts.monoStyle(
                          color: on ? c.onAccent : c.text,
                          fontSize: 13,
                          fontWeight: on ? FontWeight.w800 : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (prebuffered && !on)
                      Positioned(
                        top: 4,
                        right: 4,
                        child: Tooltip(
                          message: '已预缓冲，秒开切换',
                          child: Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: c.accent.withValues(alpha: 0.8),
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 18),
        Divider(color: c.hairline, height: 1),
        const SizedBox(height: 12),
        Text('当前解码与预缓冲', style: TextStyle(color: c.secondary, fontSize: 12)),
        const SizedBox(height: 6),
        Text(
          '${(ctrl.usingSoftwareFallback || !ctrl.settings.hardwareDecode) ? "libmpv 软件解码" : "libmpv 硬件解码 (auto-copy)"}\n'
          '切集预缓冲：${ctrl.settings.prebufferEpisodes > 0 ? "提前预载后 ${ctrl.settings.prebufferEpisodes} 集" : "已关闭"}\n'
          '本地代理端口 127.0.0.1:${ctrl.core?.proxyPort ?? 0}',
          style: IdjFonts.monoStyle(color: c.text, fontSize: 11.8, height: 1.65),
        ),
      ],
    );
  }

  Widget _buildQualityTab(IdjColors c, AppController ctrl) {
    final streams = ctrl.activePlayResult?.streams ?? const [];
    return ListView(
      children: [
        Text('清晰度切换', style: TextStyle(color: c.secondary, fontSize: 12.5)),
        const SizedBox(height: 10),
        if (streams.isEmpty)
          Text('默认单一清晰度', style: TextStyle(color: c.tertiary, fontSize: 13))
        else
          ...List.generate(streams.length, (i) {
            final s = streams[i];
            final on = i == ctrl.activeStreamIndex;
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: YMControlSurface(
                radius: 12,
                focused: on,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                onTap: () async {
                  await ctrl.selectStream(i);
                  if (mounted) setState(() {});
                },
                child: Row(
                  children: [
                    Text(s.name, style: TextStyle(color: on ? c.accent : c.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                    const Spacer(),
                    Text(s.format.toUpperCase(), style: TextStyle(color: c.secondary, fontSize: 11.5, fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback)),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _buildDanmakuTab(IdjColors c, AppController ctrl) {
    final dmCount = ctrl.activePlayResult?.danmaku.length ?? 0;
    return ListView(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('开启弹幕（防碰撞固定轨道）', style: TextStyle(color: c.text, fontSize: 13.5)),
            YMToggleSwitch(
              value: ctrl.settings.danmakuEnabled,
              onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(danmakuEnabled: v)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          dmCount > 0 ? '当前分集已载入 $dmCount 条弹幕' : '当前分集暂无弹幕数据',
          style: TextStyle(color: c.tertiary, fontSize: 12),
        ),
        const SizedBox(height: 18),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('PC 弹幕字号', style: TextStyle(color: c.secondary, fontSize: 12.5)),
            Text(
              '${ctrl.settings.danmakuFontSize.round()} px',
              style: IdjFonts.monoStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700),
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
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('不透明度', style: TextStyle(color: c.secondary, fontSize: 12.5)),
            Text(
              '${(ctrl.settings.danmakuOpacity * 100).round()}%',
              style: IdjFonts.monoStyle(color: c.text, fontSize: 12),
            ),
          ],
        ),
        Slider(
          value: ctrl.settings.danmakuOpacity.clamp(0.25, 1.0),
          min: 0.25,
          max: 1.0,
          activeColor: c.accent,
          onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(danmakuOpacity: v)),
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('显示区域（顶部占比）', style: TextStyle(color: c.secondary, fontSize: 12.5)),
            Text(
              '${(ctrl.settings.danmakuTopRatio * 100).round()}%',
              style: IdjFonts.monoStyle(color: c.text, fontSize: 12),
            ),
          ],
        ),
        Slider(
          value: ctrl.settings.danmakuTopRatio.clamp(0.15, 0.75),
          min: 0.15,
          max: 0.75,
          divisions: 12,
          activeColor: c.accent,
          onChanged: (v) => ctrl.updateSettings(ctrl.settings.copyWith(danmakuTopRatio: v)),
        ),
      ],
    );
  }

  Widget _buildShortcutFooter(IdjColors c) {
    Widget cap(String k, String label) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
              ),
              child: Text(k, style: TextStyle(color: c.text, fontSize: 11, fontFamily: IdjFonts.mono, fontFamilyFallback: IdjFonts.monoFallback)),
            ),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(color: c.secondary, fontSize: 12)),
          ],
        );
    return Row(
      children: [
        cap('Space', '播放'),
        const SizedBox(width: 14),
        cap('← / →', '快进 5s'),
        const SizedBox(width: 14),
        cap('↑ / ↓', '上下集'),
        const SizedBox(width: 14),
        cap('长按画面', '2.0×'),
        const SizedBox(width: 14),
        cap('D', '弹幕'),
        const SizedBox(width: 14),
        cap('M / ±', '音量'),
        const SizedBox(width: 14),
        cap('P', '9:16 小窗'),
        const SizedBox(width: 14),
        cap('F / F11', '全屏'),
        const Spacer(),
        Text('双击画面切换全屏 · 9:16 竖屏支持滚轮切集', style: TextStyle(color: c.tertiary, fontSize: 12)),
      ],
    );
  }

  String _fmtRate(double r) => '${r.toStringAsFixed(2).replaceAll(RegExp(r'\.?0+$'), '')}×';

  String _fmtDur(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }
}

// ==================== Mobile-Parity On-Media Glass Controls ====================

class _CircleGlassIcon extends StatelessWidget {
  final IconData icon;
  final double size;
  final double iconSize;
  final bool accent;
  final bool dimmed;
  final String? tooltip;
  final VoidCallback? onTap;

  const _CircleGlassIcon({
    required this.icon,
    this.size = 34,
    this.iconSize = 18,
    this.accent = false,
    this.dimmed = false,
    this.tooltip,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    Widget w = MouseRegion(
      cursor: onTap != null ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: onTap,
        child: Opacity(
          opacity: dimmed ? 0.35 : 1.0,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: accent ? c.accent.withValues(alpha: 0.20) : Colors.black.withValues(alpha: 0.44),
              shape: BoxShape.circle,
              border: Border.all(
                color: accent ? c.accent.withValues(alpha: 0.6) : Colors.white.withValues(alpha: 0.18),
                width: 0.8,
              ),
            ),
            child: Icon(icon, color: accent ? c.accent : Colors.white, size: iconSize),
          ),
        ),
      ),
    );
    if (tooltip != null) w = Tooltip(message: tooltip!, child: w);
    return w;
  }
}

class _MiniClusterIcon extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback onTap;

  const _MiniClusterIcon({
    required this.icon,
    required this.color,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: SizedBox(
            width: 30,
            height: 28,
            child: Icon(icon, color: color, size: 15),
          ),
        ),
      ),
    );
  }
}

class _DockPill extends StatelessWidget {
  final IconData? icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _DockPill({
    this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            color: active ? c.accent.withValues(alpha: 0.20) : Colors.black.withValues(alpha: 0.44),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active ? c.accent.withValues(alpha: 0.55) : Colors.white.withValues(alpha: 0.18),
              width: 0.8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, color: active ? c.accent : Colors.white, size: 14),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: active ? c.accent : Colors.white,
                    fontSize: 12.2,
                    fontWeight: FontWeight.w700,
                    fontFamily: icon == null ? IdjFonts.mono : null,
                    fontFamilyFallback: icon == null ? IdjFonts.monoFallback : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
