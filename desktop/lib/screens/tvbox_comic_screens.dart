import 'dart:async';
import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/doodle_kit.dart';
import '../theme/idj_theme.dart';
import '../theme/skeleton_kit.dart';
import '../widgets/desktop_chrome.dart';
import '../widgets/pc_management_dialogs.dart';

// ==================== 1. TVBox & Live TV (with Fullscreen Immersive Theater Mode) ====================

class TvBoxScreen extends StatefulWidget {
  final AppController ctrl;
  const TvBoxScreen({super.key, required this.ctrl});

  @override
  State<TvBoxScreen> createState() => _TvBoxScreenState();
}

class _TvBoxScreenState extends State<TvBoxScreen> {
  final _focusNode = FocusNode();
  int _selectedSourceIdx = 0;
  String? _selectedGroup;
  TvChannel? _playingChannel;
  bool _immersiveHudVisible = true;
  bool _immersiveChannelDrawer = false;
  Timer? _hudTimer;

  @override
  void dispose() {
    _hudTimer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _openAddLiveDialog() async {
    await showDialog<bool>(
      context: context,
      builder: (_) => AddLiveSourceDialog(ctrl: widget.ctrl),
    );
  }

  void _flashHud() {
    if (!_immersiveHudVisible) {
      setState(() => _immersiveHudVisible = true);
    }
    _hudTimer?.cancel();
    _hudTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && widget.ctrl.tvImmersive && !_immersiveChannelDrawer) {
        setState(() => _immersiveHudVisible = false);
      }
    });
  }

  void _enterImmersive() {
    widget.ctrl.setTvImmersive(true);
    _focusNode.requestFocus();
    _flashHud();
  }

  void _exitImmersive() {
    _hudTimer?.cancel();
    setState(() {
      _immersiveChannelDrawer = false;
      _immersiveHudVisible = true;
    });
    widget.ctrl.setTvImmersive(false);
  }

  void _zapChannel(List<TvChannel> channels, int delta) {
    if (channels.isEmpty) return;
    final curIdx = _playingChannel == null
        ? -1
        : channels.indexWhere((ch) => ch.url == _playingChannel!.url);
    final nextIdx = curIdx < 0
        ? 0
        : (curIdx + delta + channels.length) % channels.length;
    final target = channels[nextIdx];
    setState(() => _playingChannel = target);
    widget.ctrl.playLiveChannel(target);
    _flashHud();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event, List<TvChannel> filtered) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.keyF) {
      if (widget.ctrl.tvImmersive) {
        _exitImmersive();
      } else if (_playingChannel != null) {
        _enterImmersive();
      }
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.escape && widget.ctrl.tvImmersive) {
      if (_immersiveChannelDrawer) {
        setState(() => _immersiveChannelDrawer = false);
      } else {
        _exitImmersive();
      }
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyC && widget.ctrl.tvImmersive) {
      setState(() => _immersiveChannelDrawer = !_immersiveChannelDrawer);
      _flashHud();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowUp && widget.ctrl.tvImmersive) {
      _zapChannel(filtered, -1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowDown && widget.ctrl.tvImmersive) {
      _zapChannel(filtered, 1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.space && _playingChannel != null) {
      widget.ctrl.videoPlayer.playOrPause();
      _flashHud();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    final ctrl = widget.ctrl;

    if (!ctrl.settings.enableTvbox) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const YMTabIcon(glyph: YMTabGlyph.tvbox, size: 42, active: true),
              const SizedBox(height: 16),
              Text('TVBox 与直播模块默认关闭', style: TextStyle(color: c.text, fontSize: 19, fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
              Text(
                '与移动端 v1.0.0 保持一致，启用后可导入用户自己的 M3U 直播列表或 TVBox HTTPS 采集配置。',
                textAlign: TextAlign.center,
                style: TextStyle(color: c.secondary, fontSize: 13.5, height: 1.5),
              ),
              const SizedBox(height: 20),
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () => ctrl.updateSettings(ctrl.settings.copyWith(enableTvbox: true)),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 11),
                    decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(999)),
                    child: Text('启用 TVBox / 直播', style: TextStyle(color: c.onAccent, fontSize: 14, fontWeight: FontWeight.w800)),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final liveSrc = ctrl.liveSources.isNotEmpty
        ? ctrl.liveSources[_selectedSourceIdx.clamp(0, ctrl.liveSources.length - 1)]
        : null;
    final groups = liveSrc?.channels.map((ch) => ch.group).toSet().toList() ?? const <String>[];
    final activeGroup = _selectedGroup ?? groups.firstOrNull;
    final filtered = liveSrc == null
        ? const <TvChannel>[]
        : liveSrc.channels.where((ch) => activeGroup == null || ch.group == activeGroup).toList();

    // Fullscreen Immersive Live TV Theater
    if (ctrl.tvImmersive) {
      return Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: (n, e) => _handleKey(n, e, filtered),
        child: MouseRegion(
          onHover: (_) => _flashHud(),
          child: Container(
            color: Colors.black,
            child: Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (_immersiveChannelDrawer) {
                      setState(() => _immersiveChannelDrawer = false);
                    } else {
                      setState(() => _immersiveHudVisible = !_immersiveHudVisible);
                      if (_immersiveHudVisible) _flashHud();
                    }
                  },
                  onDoubleTap: _exitImmersive,
                  child: Video(controller: ctrl.videoController, controls: NoVideoControls),
                ),

                // Top Immersive Drag & Action Bar
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    ignoring: !_immersiveHudVisible,
                    child: AnimatedOpacity(
                      opacity: _immersiveHudVisible ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: Container(
                        height: 60,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.black.withValues(alpha: 0.82), Colors.transparent],
                          ),
                        ),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            WindowDragSurface(ctrl: ctrl),
                            Padding(
                              padding: EdgeInsets.fromLTRB(Platform.isMacOS ? 78 : 18, 10, 14, 10),
                              child: Row(
                                children: [
                                  YMControlSurface(
                                    radius: 999,
                                    height: 34,
                                    onMedia: true,
                                    padding: const EdgeInsets.symmetric(horizontal: 13),
                                    onTap: _exitImmersive,
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.fullscreen_exit_rounded, color: Colors.white, size: 17),
                                        SizedBox(width: 5),
                                        Text('退出沉浸', style: TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700)),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _playingChannel != null
                                          ? '${_playingChannel!.name}  ·  ${_playingChannel!.group}'
                                          : '电视直播沉浸模式',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800),
                                    ),
                                  ),
                                  YMControlSurface(
                                    radius: 999,
                                    height: 34,
                                    onMedia: true,
                                    focused: _immersiveChannelDrawer,
                                    padding: const EdgeInsets.symmetric(horizontal: 13),
                                    tooltip: '展开/收起频道列表 (C)',
                                    onTap: () => setState(() => _immersiveChannelDrawer = !_immersiveChannelDrawer),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.list_rounded,
                                            color: _immersiveChannelDrawer ? c.accent : Colors.white, size: 17),
                                        const SizedBox(width: 5),
                                        Text(
                                          '频道 (${filtered.length})',
                                          style: TextStyle(
                                            color: _immersiveChannelDrawer ? c.accent : Colors.white,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ],
                                    ),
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
                      ),
                    ),
                  ),
                ),

                // Bottom Immersive Control Pill
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 20,
                  child: IgnorePointer(
                    ignoring: !_immersiveHudVisible,
                    child: AnimatedOpacity(
                      opacity: _immersiveHudVisible ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: Center(
                        child: YMDockSurface(
                          radius: 999,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              YMControlSurface(
                                radius: 999,
                                height: 32,
                                padding: const EdgeInsets.symmetric(horizontal: 11),
                                onTap: () => _zapChannel(filtered, -1),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.keyboard_arrow_up_rounded, size: 17, color: c.text),
                                    const SizedBox(width: 2),
                                    Text('上一台', style: TextStyle(color: c.text, fontSize: 12)),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              StreamBuilder<bool>(
                                stream: ctrl.videoPlayer.stream.playing,
                                initialData: ctrl.videoPlayer.state.playing,
                                builder: (_, snap) {
                                  final playing = snap.data == true;
                                  return YMControlSurface(
                                    circle: true,
                                    width: 34,
                                    height: 34,
                                    focused: true,
                                    onTap: () => ctrl.videoPlayer.playOrPause(),
                                    child: Icon(
                                      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                      size: 19,
                                      color: c.accent,
                                    ),
                                  );
                                },
                              ),
                              const SizedBox(width: 8),
                              YMControlSurface(
                                radius: 999,
                                height: 32,
                                padding: const EdgeInsets.symmetric(horizontal: 11),
                                onTap: () => _zapChannel(filtered, 1),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.keyboard_arrow_down_rounded, size: 17, color: c.text),
                                    const SizedBox(width: 2),
                                    Text('下一台', style: TextStyle(color: c.text, fontSize: 12)),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              StreamBuilder<double>(
                                stream: ctrl.videoPlayer.stream.volume,
                                initialData: ctrl.videoPlayer.state.volume,
                                builder: (_, snap) {
                                  final muted = (snap.data ?? 100.0) <= 0.5;
                                  return YMControlSurface(
                                    circle: true,
                                    width: 32,
                                    height: 32,
                                    onTap: () => ctrl.videoPlayer.setVolume(muted ? 100.0 : 0.0),
                                    child: Icon(
                                      muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                                      size: 16,
                                      color: muted ? c.accent : c.text,
                                    ),
                                  );
                                },
                              ),
                              const SizedBox(width: 10),
                              Text(
                                '↑↓ 换台 · C 频道 · Esc 退出',
                                style: IdjFonts.monoStyle(color: c.secondary, fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

                // Slide-out Glass Channel Drawer over Immersive Live Video
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  top: 66,
                  bottom: 20,
                  right: _immersiveChannelDrawer ? 16 : -340,
                  width: 310,
                  child: YMDockSurface(
                    radius: 18,
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text('直播频道切换', style: TextStyle(color: c.text, fontSize: 14.5, fontWeight: FontWeight.w800)),
                            const Spacer(),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed: () => setState(() => _immersiveChannelDrawer = false),
                              icon: Icon(Icons.close_rounded, color: c.secondary, size: 17),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        HorizontalWheelScrollView(
                          height: 30,
                          child: Row(
                            children: groups.map((g) {
                              final on = g == activeGroup;
                              return Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: YMControlSurface(
                                  radius: 999,
                                  focused: on,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                  onTap: () => setState(() => _selectedGroup = g),
                                  child: Text(g, style: TextStyle(color: on ? c.accent : c.secondary, fontSize: 11.5)),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Expanded(
                          child: ListView.separated(
                            itemCount: filtered.length,
                            separatorBuilder: (_, _) => Divider(color: c.hairline, height: 1),
                            itemBuilder: (_, i) {
                              final ch = filtered[i];
                              final on = _playingChannel?.url == ch.url;
                              return ListTile(
                                dense: true,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                                title: Text(
                                  ch.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: on ? c.accent : c.text,
                                    fontSize: 13,
                                    fontWeight: on ? FontWeight.w800 : FontWeight.w500,
                                  ),
                                ),
                                trailing: on ? Icon(Icons.equalizer_rounded, color: c.accent, size: 16) : null,
                                onTap: () {
                                  setState(() => _playingChannel = ch);
                                  ctrl.playLiveChannel(ch);
                                },
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Standard Split Channel-List + Preview Monitor Mode
    return Focus(
      focusNode: _focusNode,
      onKeyEvent: (n, e) => _handleKey(n, e, filtered),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(92, 62, 28, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            YMDoodleSectionHeader(
              title: 'TVBox 与直播',
              note: ctrl.liveSources.isEmpty ? null : '${ctrl.liveSources.length} 个直播列表',
              trailing: YMAsyncButton(
                label: '导入直播源 / TVBox',
                icon: Icons.add_rounded,
                filled: true,
                height: 34,
                loading: ctrl.importingSource,
                onPressed: _openAddLiveDialog,
              ),
            ),
            if (ctrl.liveSources.isNotEmpty) ...[
              const SizedBox(height: 10),
              HorizontalWheelScrollView(
                height: 34,
                child: Row(
                  children: List.generate(ctrl.liveSources.length, (i) {
                    final src = ctrl.liveSources[i];
                    final on = i == _selectedSourceIdx.clamp(0, ctrl.liveSources.length - 1);
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: YMControlSurface(
                        radius: 999,
                        height: 32,
                        focused: on,
                        padding: const EdgeInsets.only(left: 12, right: 6),
                        onTap: () => setState(() {
                          _selectedSourceIdx = i;
                          _selectedGroup = null;
                        }),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${src.name} (${src.channels.length})',
                              style: TextStyle(
                                color: on ? c.accent : c.text,
                                fontSize: 12.5,
                                fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                              ),
                            ),
                            const SizedBox(width: 4),
                            GestureDetector(
                              onTap: () async {
                                await ctrl.removeLiveSource(src.id);
                                if (mounted) {
                                  setState(() {
                                    _selectedSourceIdx = 0;
                                    _selectedGroup = null;
                                  });
                                }
                              },
                              child: Icon(Icons.close_rounded, size: 14, color: c.tertiary),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ),
              ),
            ],
            const SizedBox(height: 14),
            Expanded(
              child: liveSrc == null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '暂无直播列表，点击下方按钮导入 M3U / TVBox 配置，或直接拖入 .m3u / .json 文件',
                            style: TextStyle(color: c.secondary, fontSize: 14),
                          ),
                          const SizedBox(height: 14),
                          YMAsyncButton(
                            label: '导入直播源 / TVBox',
                            icon: Icons.live_tv_rounded,
                            filled: true,
                            height: 38,
                            onPressed: _openAddLiveDialog,
                          ),
                        ],
                      ),
                    )
                  : Row(
                      children: [
                        // Left 300px Channel Groups + Channel List
                        SizedBox(
                          width: 300,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              HorizontalWheelScrollView(
                                height: 32,
                                child: Row(
                                  children: groups.map((g) {
                                    final on = g == activeGroup;
                                    return Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: YMControlSurface(
                                        radius: 999,
                                        focused: on,
                                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                                        onTap: () => setState(() => _selectedGroup = g),
                                        child: Text(g, style: TextStyle(color: on ? c.accent : c.secondary, fontSize: 12)),
                                      ),
                                    );
                                  }).toList(),
                                ),
                              ),
                              const SizedBox(height: 12),
                              Expanded(
                                child: ListView.separated(
                                  itemCount: filtered.length,
                                  separatorBuilder: (_, _) => Divider(color: c.hairline, height: 1),
                                  itemBuilder: (_, i) {
                                    final ch = filtered[i];
                                    final on = _playingChannel?.url == ch.url;
                                    return ListTile(
                                      dense: true,
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                                      title: Text(
                                        ch.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: on ? c.accent : c.text,
                                          fontSize: 13.5,
                                          fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                                        ),
                                      ),
                                      trailing: on
                                          ? Icon(Icons.equalizer_rounded, color: c.accent, size: 17)
                                          : null,
                                      onTap: () {
                                        setState(() => _playingChannel = ch);
                                        ctrl.playLiveChannel(ch);
                                      },
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 18),
                        // Right Live Monitor Stage with 1-click Immersive Theater button!
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(18),
                            child: Container(
                              color: Colors.black,
                              child: _playingChannel == null
                                  ? Center(
                                      child: Text('点击左侧频道即刻预览直播（支持双击或按 F 进入沉浸剧场模式）',
                                          style: TextStyle(color: c.secondary, fontSize: 14)),
                                    )
                                  : Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        GestureDetector(
                                          onDoubleTap: _enterImmersive,
                                          child: Video(controller: ctrl.videoController),
                                        ),
                                        Positioned(
                                          top: 14,
                                          right: 14,
                                          child: YMControlSurface(
                                            radius: 999,
                                            height: 34,
                                            onMedia: true,
                                            focused: true,
                                            padding: const EdgeInsets.symmetric(horizontal: 13),
                                            tooltip: '进入沉浸全屏看电视 (F)',
                                            onTap: _enterImmersive,
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(Icons.fullscreen_rounded, size: 17, color: c.accent),
                                                const SizedBox(width: 5),
                                                Text('沉浸模式',
                                                    style: TextStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w700)),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

// ==================== 2. Pro Desktop Comic Reader (Zero-Flash Lazy Loading, Auto-Play, Keyboard, Fullscreen) ====================

enum _ComicMode { single, dual, webtoon }

class ComicScreen extends StatefulWidget {
  final AppController ctrl;
  const ComicScreen({super.key, required this.ctrl});

  @override
  State<ComicScreen> createState() => _ComicScreenState();
}

class _ComicScreenState extends State<ComicScreen> {
  final _focusNode = FocusNode();
  final _pageCtrl = PageController();
  final _scrollCtrl = ScrollController();

  _ComicMode _mode = _ComicMode.single;
  int _currentPage = 0; // index of PageView (page or dual spread) or approximate webtoon page
  bool _autoPlaying = false;
  int _autoIntervalSec = 4; // 3 | 4 | 6 | 8 sec per page (or scroll speed in webtoon)
  Timer? _autoTimer;
  bool _showChapterDrawer = false;
  bool _hudVisible = true;
  Timer? _hudTimer;
  String _lastChapterKey = '';

  @override
  void initState() {
    super.initState();
    _mode = widget.ctrl.comicDualPage ? _ComicMode.dual : _ComicMode.webtoon;
    _scrollCtrl.addListener(_onWebtoonScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _hudTimer?.cancel();
    _scrollCtrl.removeListener(_onWebtoonScroll);
    _scrollCtrl.dispose();
    _pageCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  int _totalSlides(int imageCount) {
    if (imageCount <= 0) return 0;
    return _mode == _ComicMode.dual ? (imageCount / 2).ceil() : imageCount;
  }

  void _syncChapterChange() {
    final ctrl = widget.ctrl;
    final key = '${ctrl.activeComic?.sid ?? ""}:${ctrl.activeComicChapterIndex}:${ctrl.comicImages.length}';
    if (key != _lastChapterKey) {
      _lastChapterKey = key;
      _currentPage = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_pageCtrl.hasClients) _pageCtrl.jumpToPage(0);
        if (_scrollCtrl.hasClients) _scrollCtrl.jumpTo(0);
        _prefetchWindow(0);
      });
    }
  }

  void _prefetchWindow(int slideIdx) {
    final imgs = widget.ctrl.comicImages;
    if (imgs.isEmpty || !mounted) return;
    final imgStart = _mode == _ComicMode.dual ? slideIdx * 2 : slideIdx;
    // Prefetch ONLY next 2 images ahead — never flood the whole book at once!
    for (int i = imgStart + 1; i <= (imgStart + 2).clamp(0, imgs.length - 1); i++) {
      final url = imgs[i].displayUrl;
      if (url.isNotEmpty) {
        unawaited(precacheImage(NetworkImage(url), context).catchError((_) {}));
      }
    }
  }

  void _onWebtoonScroll() {
    if (_mode != _ComicMode.webtoon || !_scrollCtrl.hasClients) return;
    final imgs = widget.ctrl.comicImages;
    if (imgs.isEmpty) return;
    final max = _scrollCtrl.position.maxScrollExtent;
    if (max <= 0) return;
    final approx = ((_scrollCtrl.offset / max) * (imgs.length - 1)).round().clamp(0, imgs.length - 1);
    if (approx != _currentPage) {
      setState(() => _currentPage = approx);
      _prefetchWindow(approx);
    }
  }

  void _flashHud() {
    if (!_hudVisible) setState(() => _hudVisible = true);
    _hudTimer?.cancel();
    if (widget.ctrl.comicImmersive) {
      _hudTimer = Timer(const Duration(seconds: 3), () {
        if (mounted && widget.ctrl.comicImmersive && !_showChapterDrawer) {
          setState(() => _hudVisible = false);
        }
      });
    }
  }

  void _goToSlide(int target) {
    final ctrl = widget.ctrl;
    final total = _totalSlides(ctrl.comicImages.length);
    if (total <= 0) return;
    if (target < 0) {
      if (ctrl.activeComicChapterIndex > 0) {
        ctrl.loadComicChapter(ctrl.activeComicChapterIndex - 1);
      } else {
        ctrl.showToast('已经是第一话第一页');
      }
      return;
    }
    if (target >= total) {
      final chLen = ctrl.activeComic?.chapters.length ?? 0;
      if (ctrl.activeComicChapterIndex + 1 < chLen) {
        ctrl.loadComicChapter(ctrl.activeComicChapterIndex + 1);
      } else {
        _stopAutoPlay();
        ctrl.showToast('已经是最后一页');
      }
      return;
    }
    setState(() => _currentPage = target);
    if (_mode != _ComicMode.webtoon && _pageCtrl.hasClients) {
      _pageCtrl.animateToPage(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
    _prefetchWindow(target);
  }

  void _stepPage(int delta) {
    if (_mode == _ComicMode.webtoon) {
      if (_scrollCtrl.hasClients) {
        final next = (_scrollCtrl.offset + delta * 520.0)
            .clamp(0.0, _scrollCtrl.position.maxScrollExtent);
        _scrollCtrl.animateTo(
          next,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
      return;
    }
    _goToSlide(_currentPage + delta);
  }

  void _toggleAutoPlay() {
    if (_autoPlaying) {
      _stopAutoPlay();
    } else {
      _startAutoPlay();
    }
  }

  void _startAutoPlay() {
    _autoTimer?.cancel();
    setState(() => _autoPlaying = true);
    if (_mode == _ComicMode.webtoon) {
      // Smooth 30fps auto-scroll in webtoon mode
      _autoTimer = Timer.periodic(const Duration(milliseconds: 33), (_) {
        if (!mounted || !_scrollCtrl.hasClients) return;
        final speedPx = switch (_autoIntervalSec) {
          3 => 4.2,
          4 => 2.8,
          6 => 1.8,
          _ => 1.2,
        };
        final max = _scrollCtrl.position.maxScrollExtent;
        if (_scrollCtrl.offset >= max - 2) {
          final chLen = widget.ctrl.activeComic?.chapters.length ?? 0;
          if (widget.ctrl.activeComicChapterIndex + 1 < chLen) {
            widget.ctrl.loadComicChapter(widget.ctrl.activeComicChapterIndex + 1);
          } else {
            _stopAutoPlay();
          }
          return;
        }
        _scrollCtrl.jumpTo((_scrollCtrl.offset + speedPx).clamp(0.0, max));
      });
    } else {
      _autoTimer = Timer.periodic(Duration(seconds: _autoIntervalSec), (_) {
        if (!mounted) return;
        _goToSlide(_currentPage + 1);
      });
    }
    widget.ctrl.showToast(_mode == _ComicMode.webtoon ? '已开启自动滚屏（空格暂停）' : '已开启自动翻页：每 ${_autoIntervalSec}s 翻页');
  }

  void _stopAutoPlay() {
    _autoTimer?.cancel();
    _autoTimer = null;
    if (_autoPlaying) {
      setState(() => _autoPlaying = false);
    }
  }

  void _cycleAutoSpeed() {
    const opts = [3, 4, 6, 8];
    final next = opts[(opts.indexOf(_autoIntervalSec) + 1) % opts.length];
    setState(() => _autoIntervalSec = next);
    if (_autoPlaying) _startAutoPlay();
  }

  void _setMode(_ComicMode next) {
    final wasAuto = _autoPlaying;
    _stopAutoPlay();
    setState(() {
      _mode = next;
      _currentPage = 0;
    });
    widget.ctrl.setComicDualPage(next == _ComicMode.dual);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _pageCtrl.hasClients) _pageCtrl.jumpToPage(0);
      if (wasAuto) _startAutoPlay();
    });
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final ctrl = widget.ctrl;
    final key = event.logicalKey;
    final rtl = _mode == _ComicMode.dual && ctrl.comicRtl;

    if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.keyD || key == LogicalKeyboardKey.pageDown) {
      _stepPage(rtl ? -1 : 1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.keyA || key == LogicalKeyboardKey.pageUp) {
      _stepPage(rtl ? 1 : -1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowDown) {
      _stepPage(1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _stepPage(-1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.space) {
      _toggleAutoPlay();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.bracketLeft) {
      ctrl.loadComicChapter(ctrl.activeComicChapterIndex - 1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.bracketRight) {
      ctrl.loadComicChapter(ctrl.activeComicChapterIndex + 1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyF) {
      ctrl.setComicImmersive(!ctrl.comicImmersive);
      _flashHud();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.escape) {
      if (_showChapterDrawer) {
        setState(() => _showChapterDrawer = false);
      } else if (ctrl.comicImmersive) {
        ctrl.setComicImmersive(false);
        setState(() => _hudVisible = true);
      } else {
        _stopAutoPlay();
        ctrl.closeComic();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    final ctrl = widget.ctrl;
    final detail = ctrl.activeComic;

    if (detail == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.only(left: 72),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const YMTabIcon(glyph: YMTabGlyph.comic, size: 42, active: true),
              const SizedBox(height: 16),
              Text('宽屏漫画阅览室', style: TextStyle(color: c.text, fontSize: 20, fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
              Text(
                '安装漫画类型 .idjplugin 后，在首页点开任意漫画即可使用单页、日漫双页或懒加载条漫阅览。',
                style: TextStyle(color: c.secondary, fontSize: 13.5),
              ),
              const SizedBox(height: 18),
              YMControlSurface(
                radius: 999,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                onTap: () => ctrl.setTab(NavTab.home),
                child: Text('返回首页挑漫画', style: TextStyle(color: c.accent, fontSize: 13, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        ),
      );
    }

    _syncChapterChange();
    final chapter = detail.chapters.elementAtOrNull(ctrl.activeComicChapterIndex);
    final totalSlides = _totalSlides(ctrl.comicImages.length);
    final safeSlide = totalSlides > 0 ? _currentPage.clamp(0, totalSlides - 1) : 0;
    final immersive = ctrl.comicImmersive;
    final showChrome = !immersive || _hudVisible || _showChapterDrawer;

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: MouseRegion(
        onHover: (_) {
          if (immersive) _flashHud();
        },
        child: Container(
          color: immersive ? const Color(0xFF070709) : c.bg,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Main Lazy Comic Stage
              Padding(
                padding: EdgeInsets.fromLTRB(
                  immersive ? 12 : 88,
                  immersive ? 10 : 104,
                  immersive ? 12 : 24,
                  immersive ? 10 : 76,
                ),
                child: ctrl.loadingComic
                    ? YMComicPagesSkeleton(dualPage: _mode == _ComicMode.dual)
                    : ctrl.comicImages.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('当前章节暂无图片', style: TextStyle(color: c.secondary, fontSize: 14)),
                                const SizedBox(height: 12),
                                YMControlSurface(
                                  radius: 999,
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                                  onTap: () => ctrl.loadComicChapter(ctrl.activeComicChapterIndex, forceRefresh: true),
                                  child: Text('重新加载', style: TextStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w700)),
                                ),
                              ],
                            ),
                          )
                        : _buildComicCanvas(c, ctrl, totalSlides),
              ),

              // Top Floating Reader Header (Back / Title / Chapter Picker / Fullscreen / Win Captions)
              Positioned(
                top: immersive ? 0 : 52,
                left: immersive ? 0 : 88,
                right: immersive ? 0 : 24,
                child: IgnorePointer(
                  ignoring: !showChrome,
                  child: AnimatedOpacity(
                    opacity: showChrome ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 180),
                    child: Container(
                      height: immersive ? 52 : 44,
                      decoration: immersive
                          ? BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Colors.black.withValues(alpha: 0.85), Colors.transparent],
                              ),
                            )
                          : null,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (immersive) WindowDragSurface(ctrl: ctrl),
                          Padding(
                            padding: EdgeInsets.only(
                              left: immersive && Platform.isMacOS ? 76 : (immersive ? 16 : 0),
                              right: immersive ? 12 : 0,
                            ),
                            child: Row(
                              children: [
                                YMControlSurface(
                                  radius: 999,
                                  height: 34,
                                  onMedia: immersive,
                                  padding: const EdgeInsets.symmetric(horizontal: 12),
                                  tooltip: '退出漫画返回上一页 (Esc)',
                                  onTap: () {
                                    _stopAutoPlay();
                                    ctrl.closeComic();
                                  },
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.chevron_left_rounded,
                                          size: 18, color: immersive ? Colors.white : c.text),
                                      const SizedBox(width: 2),
                                      Text('返回',
                                          style: TextStyle(
                                            color: immersive ? Colors.white : c.text,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w700,
                                          )),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          '${detail.title}  ·  ${chapter?.name ?? "第 ${ctrl.activeComicChapterIndex + 1} 话"}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: immersive ? Colors.white : c.text,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      if (totalSlides > 0) ...[
                                        const SizedBox(width: 10),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: c.accentSoft,
                                            borderRadius: BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            '${safeSlide + 1} / $totalSlides',
                                            style: IdjFonts.monoStyle(
                                              color: c.accent,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                YMControlSurface(
                                  radius: 999,
                                  height: 32,
                                  onMedia: immersive,
                                  focused: _showChapterDrawer,
                                  padding: const EdgeInsets.symmetric(horizontal: 11),
                                  onTap: () => setState(() => _showChapterDrawer = !_showChapterDrawer),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.menu_book_rounded,
                                          size: 14.5,
                                          color: _showChapterDrawer
                                              ? c.accent
                                              : (immersive ? Colors.white : c.text)),
                                      const SizedBox(width: 5),
                                      Text(
                                        '目录 (${detail.chapters.length})',
                                        style: TextStyle(
                                          color: _showChapterDrawer
                                              ? c.accent
                                              : (immersive ? Colors.white : c.text),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                YMControlSurface(
                                  radius: 999,
                                  height: 32,
                                  onMedia: immersive,
                                  focused: immersive,
                                  padding: const EdgeInsets.symmetric(horizontal: 11),
                                  tooltip: immersive ? '退出全屏沉浸 (F / Esc)' : '全屏沉浸阅读 (F)',
                                  onTap: () {
                                    ctrl.setComicImmersive(!immersive);
                                    _flashHud();
                                  },
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        immersive ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                                        size: 16,
                                        color: immersive ? c.accent : c.text,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        immersive ? '退出全屏' : '全屏',
                                        style: TextStyle(
                                          color: immersive ? c.accent : c.text,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (immersive && !Platform.isMacOS) ...[
                                  const SizedBox(width: 10),
                                  WindowCaptionButtons(ctrl: ctrl, onMedia: true),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // Bottom Floating Reader Dock (Prev/Next Page & Chapter, Auto-Play, Reading Mode, Keyboard Hint)
              Positioned(
                bottom: 16,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  ignoring: !showChrome,
                  child: AnimatedOpacity(
                    opacity: showChrome ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 180),
                    child: Center(
                      child: YMDockSurface(
                        radius: 999,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            YMControlSurface(
                              radius: 999,
                              height: 30,
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              tooltip: '上一话 ([)',
                              onTap: () => ctrl.loadComicChapter(ctrl.activeComicChapterIndex - 1),
                              child: Center(widthFactor: 1.0, child: Text('上一话', style: TextStyle(color: c.text, fontSize: 12))),
                            ),
                            const SizedBox(width: 6),
                            YMControlSurface(
                              circle: true,
                              width: 30,
                              height: 30,
                              tooltip: '上一页 (←)',
                              onTap: () => _stepPage(-1),
                              child: Icon(Icons.chevron_left_rounded, size: 18, color: c.text),
                            ),
                            const SizedBox(width: 6),
                            YMControlSurface(
                              radius: 999,
                              height: 30,
                              focused: _autoPlaying,
                              padding: const EdgeInsets.symmetric(horizontal: 11),
                              tooltip: '自动翻页 / 自动滚屏 (Space)',
                              onTap: _toggleAutoPlay,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _autoPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                    size: 15,
                                    color: _autoPlaying ? c.accent : c.text,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    _autoPlaying ? '暂停自动' : '自动播放',
                                    style: TextStyle(
                                      color: _autoPlaying ? c.accent : c.text,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 4),
                            YMControlSurface(
                              radius: 999,
                              height: 30,
                              padding: const EdgeInsets.symmetric(horizontal: 9),
                              tooltip: '点击切换自动播放速度',
                              onTap: _cycleAutoSpeed,
                              child: Center(
                                widthFactor: 1.0,
                                child: Text(
                                  '${_autoIntervalSec}s',
                                  style: IdjFonts.monoStyle(color: c.secondary, fontSize: 11.5, fontWeight: FontWeight.w700),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            YMControlSurface(
                              circle: true,
                              width: 30,
                              height: 30,
                              tooltip: '下一页 (→)',
                              onTap: () => _stepPage(1),
                              child: Icon(Icons.chevron_right_rounded, size: 18, color: c.text),
                            ),
                            const SizedBox(width: 10),
                            YMSegmentedTabs(
                              labels: const ['单页', '双页', '条漫'],
                              selectedIndex: _mode.index,
                              onChanged: (i) => _setMode(_ComicMode.values[i]),
                              height: 30,
                            ),
                            if (_mode == _ComicMode.dual) ...[
                              const SizedBox(width: 6),
                              YMControlSurface(
                                radius: 999,
                                height: 30,
                                padding: const EdgeInsets.symmetric(horizontal: 9),
                                tooltip: '切换日漫右翻/左翻方向',
                                onTap: () => ctrl.setComicRtl(!ctrl.comicRtl),
                                child: Center(
                                  widthFactor: 1.0,
                                  child: Text(
                                    ctrl.comicRtl ? '日漫 RTL' : '左→右',
                                    style: TextStyle(color: c.secondary, fontSize: 11.5, fontWeight: FontWeight.w600),
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(width: 8),
                            YMControlSurface(
                              radius: 999,
                              height: 30,
                              focused: true,
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              tooltip: '下一话 (])',
                              onTap: () => ctrl.loadComicChapter(ctrl.activeComicChapterIndex + 1),
                              child: Center(
                                widthFactor: 1.0,
                                child: Text('下一话', style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700)),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // Slide-out Chapter Directory Drawer
              AnimatedPositioned(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                top: immersive ? 58 : 102,
                bottom: 72,
                right: _showChapterDrawer ? 20 : -320,
                width: 286,
                child: YMDockSurface(
                  radius: 18,
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text('章节目录 (${detail.chapters.length})',
                              style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w800)),
                          const Spacer(),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setState(() => _showChapterDrawer = false),
                            icon: Icon(Icons.close_rounded, color: c.secondary, size: 17),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        child: ListView.separated(
                          itemCount: detail.chapters.length,
                          separatorBuilder: (_, _) => Divider(color: c.hairline, height: 1),
                          itemBuilder: (_, i) {
                            final ch = detail.chapters[i];
                            final on = i == ctrl.activeComicChapterIndex;
                            return ListTile(
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                              title: Text(
                                ch.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: on ? c.accent : c.text,
                                  fontSize: 13,
                                  fontWeight: on ? FontWeight.w800 : FontWeight.w500,
                                ),
                              ),
                              trailing: on ? Icon(Icons.check_rounded, color: c.accent, size: 16) : null,
                              onTap: () {
                                setState(() => _showChapterDrawer = false);
                                ctrl.loadComicChapter(i);
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildComicCanvas(IdjColors c, AppController ctrl, int totalSlides) {
    if (_mode == _ComicMode.webtoon) {
      // Lazy-loaded vertical webtoon with FIXED minimum placeholder height so ListView
      // NEVER mounts or fires requests for the whole book at once (eliminates flashing & spoilers!)
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: ListView.builder(
            controller: _scrollCtrl,
            scrollCacheExtent: const ScrollCacheExtent.pixels(1400),
            addAutomaticKeepAlives: false,
            itemCount: ctrl.comicImages.length,
            itemBuilder: (_, i) => _LazyComicPage(
              key: ValueKey('comic_wt_${ctrl.activeComicChapterIndex}_$i'),
              url: ctrl.comicImages[i].displayUrl,
              pageNumber: i + 1,
              webtoon: true,
            ),
          ),
        ),
      );
    }

    // Single-Page or Dual-Page spread inside PageView.builder: strictly loads visible slide + 2 ahead!
    return Listener(
      onPointerSignal: (sig) {
        if (sig is PointerScrollEvent) {
          if (sig.scrollDelta.dy > 36) {
            _goToSlide(_currentPage + 1);
          } else if (sig.scrollDelta.dy < -36) {
            _goToSlide(_currentPage - 1);
          }
        }
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          PageView.builder(
            controller: _pageCtrl,
            reverse: _mode == _ComicMode.dual && ctrl.comicRtl,
            itemCount: totalSlides,
            onPageChanged: (idx) {
              setState(() => _currentPage = idx);
              _prefetchWindow(idx);
            },
            itemBuilder: (_, slideIdx) {
              if (_mode == _ComicMode.single) {
                return Center(
                  child: _LazyComicPage(
                    key: ValueKey('comic_sp_${ctrl.activeComicChapterIndex}_$slideIdx'),
                    url: ctrl.comicImages[slideIdx].displayUrl,
                    pageNumber: slideIdx + 1,
                    webtoon: false,
                  ),
                );
              }
              final first = ctrl.comicImages[slideIdx * 2];
              final second = slideIdx * 2 + 1 < ctrl.comicImages.length
                  ? ctrl.comicImages[slideIdx * 2 + 1]
                  : null;
              final leftImg = ctrl.comicRtl ? second : first;
              final rightImg = ctrl.comicRtl ? first : second;
              return Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (leftImg != null)
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: _LazyComicPage(
                          key: ValueKey('comic_dp_${ctrl.activeComicChapterIndex}_${slideIdx}_L'),
                          url: leftImg.displayUrl,
                          pageNumber: slideIdx * 2 + (ctrl.comicRtl ? 2 : 1),
                          webtoon: false,
                        ),
                      ),
                    ),
                  if (leftImg != null && rightImg != null) const SizedBox(width: 6),
                  if (rightImg != null)
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _LazyComicPage(
                          key: ValueKey('comic_dp_${ctrl.activeComicChapterIndex}_${slideIdx}_R'),
                          url: rightImg.displayUrl,
                          pageNumber: slideIdx * 2 + (ctrl.comicRtl ? 1 : 2),
                          webtoon: false,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
          // Subtle click-to-turn zones on left/right edges
          Positioned(
            left: 0,
            top: 64,
            bottom: 64,
            width: 84,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => _goToSlide(_currentPage + (_mode == _ComicMode.dual && ctrl.comicRtl ? 1 : -1)),
              ),
            ),
          ),
          Positioned(
            right: 0,
            top: 64,
            bottom: 64,
            width: 84,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => _goToSlide(_currentPage + (_mode == _ComicMode.dual && ctrl.comicRtl ? -1 : 1)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Fixed-placeholder lazy comic page image: prevents height=0 collapse in ListView so
/// Flutter never floods all 60 pages concurrently or flashes out-of-order pages!
class _LazyComicPage extends StatelessWidget {
  final String url;
  final int pageNumber;
  final bool webtoon;

  const _LazyComicPage({
    super.key,
    required this.url,
    required this.pageNumber,
    required this.webtoon,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    final img = Image.network(
      url,
      fit: webtoon ? BoxFit.fitWidth : BoxFit.contain,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      frameBuilder: (_, child, frame, wasSync) {
        if (wasSync || frame != null) {
          return child;
        }
        return _buildPlaceholder(c);
      },
      loadingBuilder: (_, child, progress) {
        if (progress == null) return child;
        return _buildPlaceholder(c, progress: progress);
      },
      errorBuilder: (_, _, _) => Container(
        height: webtoon ? 420 : double.infinity,
        color: c.surface,
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.broken_image_outlined, color: c.tertiary, size: 28),
            const SizedBox(height: 6),
            Text('第 $pageNumber 页加载失败', style: TextStyle(color: c.tertiary, fontSize: 12.5)),
          ],
        ),
      ),
    );
    if (webtoon) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: img,
      );
    }
    return img;
  }

  Widget _buildPlaceholder(IdjColors c, {ImageChunkEvent? progress}) {
    final pct = (progress != null && (progress.expectedTotalBytes ?? 0) > 0)
        ? ((progress.cumulativeBytesLoaded / progress.expectedTotalBytes!) * 100).round()
        : null;
    return Container(
      height: webtoon ? 920 : 620,
      width: webtoon ? double.infinity : 460,
      color: c.surface.withValues(alpha: 0.65),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          YMSkeletonBox(width: 140, height: 12, radius: 999),
          const SizedBox(height: 12),
          Text(
            pct != null ? '第 $pageNumber 页 · $pct%' : '正在加载第 $pageNumber 页…',
            style: IdjFonts.monoStyle(color: c.tertiary, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
