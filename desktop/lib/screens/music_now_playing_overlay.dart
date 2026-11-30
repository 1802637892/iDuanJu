import 'dart:io';
import 'package:material_ui/material_ui.dart';
import '../core/app_controller.dart';
import '../theme/doodle_kit.dart';
import '../theme/idj_theme.dart';

/// Full-bleed global Now Playing overlay opened by tapping the Music Mini Bar anywhere.
/// Never navigates away from the user's current tab; closing returns directly with Mini Bar intact.
class MusicNowPlayingOverlay extends StatefulWidget {
  final AppController ctrl;
  const MusicNowPlayingOverlay({super.key, required this.ctrl});

  @override
  State<MusicNowPlayingOverlay> createState() => _MusicNowPlayingOverlayState();
}

class _MusicNowPlayingOverlayState extends State<MusicNowPlayingOverlay>
    with SingleTickerProviderStateMixin {
  late AnimationController _vinylCtrl;
  bool _showQueue = false;

  @override
  void initState() {
    super.initState();
    _vinylCtrl = AnimationController(vsync: this, duration: const Duration(seconds: 18));
    if (widget.ctrl.musicPlaying) _vinylCtrl.repeat();
  }

  @override
  void didUpdateWidget(covariant MusicNowPlayingOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.ctrl.musicPlaying && !_vinylCtrl.isAnimating) {
      _vinylCtrl.repeat();
    } else if (!widget.ctrl.musicPlaying && _vinylCtrl.isAnimating) {
      _vinylCtrl.stop();
    }
  }

  @override
  void dispose() {
    _vinylCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    final ctrl = widget.ctrl;
    if (ctrl.musicPlaying && !_vinylCtrl.isAnimating) {
      _vinylCtrl.repeat();
    } else if (!ctrl.musicPlaying && _vinylCtrl.isAnimating) {
      _vinylCtrl.stop();
    }
    final track = ctrl.currentTrack;
    final lines = _parseLrc(ctrl.currentLyricsLrc);
    final transMap = _parseLrcMap(ctrl.currentLyricsTrans);
    final posSec = ctrl.musicPosition.inMilliseconds / 1000.0;
    int activeIdx = 0;
    for (int i = 0; i < lines.length; i++) {
      if (posSec >= lines[i].$1) activeIdx = i;
    }

    return Container(
      color: c.bg,
      padding: EdgeInsets.fromLTRB(
        Platform.isMacOS ? 32 : 28,
        Platform.isMacOS ? 18 : 16,
        32,
        24,
      ),
      child: Column(
        children: [
          // Top bar (safely clear of macOS traffic lights)
          Padding(
            padding: EdgeInsets.only(left: Platform.isMacOS ? 56 : 0),
            child: Row(
              children: [
                YMControlSurface(
                  radius: 999,
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  tooltip: '收起并返回当前页面 (Esc)',
                  onTap: () => ctrl.setMusicNowPlayingOpen(false),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.keyboard_arrow_down_rounded, color: c.text, size: 20),
                      const SizedBox(width: 4),
                      Text('收起', style: TextStyle(color: c.text, fontSize: 13, fontWeight: FontWeight.w700)),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                if (ctrl.currentAudioSource.isNotEmpty || ctrl.currentAudioQuality.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                    decoration: BoxDecoration(
                      color: c.accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: c.accent.withValues(alpha: 0.35)),
                    ),
                    child: Text(
                      ctrl.currentAudioQuality.isNotEmpty
                          ? (ctrl.currentAudioSource.isNotEmpty &&
                                  !ctrl.currentAudioQuality.contains(ctrl.currentAudioSource)
                              ? '${ctrl.currentAudioSource} · ${ctrl.currentAudioQuality}'
                              : ctrl.currentAudioQuality)
                          : ctrl.currentAudioSource,
                      style: TextStyle(
                        color: c.accent,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        fontFamily: 'Menlo',
                      ),
                    ),
                  ),
                const Spacer(),
                YMControlSurface(
                  radius: 999,
                  height: 36,
                  focused: _showQueue,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  onTap: () => setState(() => _showQueue = !_showQueue),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.queue_music_rounded, size: 16, color: _showQueue ? c.accent : c.text),
                      const SizedBox(width: 6),
                      Text(
                        '播放队列 (${ctrl.musicQueue.length})',
                        style: TextStyle(
                          color: _showQueue ? c.accent : c.text,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                if (ctrl.activeTab != NavTab.music) ...[
                  const SizedBox(width: 10),
                  YMControlSurface(
                    radius: 999,
                    height: 36,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    onTap: () {
                      ctrl.setMusicNowPlayingOpen(false);
                      ctrl.setTab(NavTab.music);
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.library_music_rounded, size: 15, color: c.secondary),
                        const SizedBox(width: 6),
                        Text('去音乐馆', style: TextStyle(color: c.text, fontSize: 12.5, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 22),
          // Main Stage: Left Vinyl Turntable + Right Synced Lyrics or Play Queue
          Expanded(
            child: Row(
              children: [
                SizedBox(
                  width: 410,
                  child: YMDockSurface(
                    radius: 24,
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        SizedBox(
                          width: 248,
                          height: 248,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              RotationTransition(
                                turns: _vinylCtrl,
                                child: _OverlayVinylDisc(coverUrl: track?.cover ?? ''),
                              ),
                              Positioned(
                                top: 4,
                                right: 10,
                                child: CustomPaint(
                                  size: const Size(60, 142),
                                  painter: _OverlayTonearmPainter(playing: ctrl.musicPlaying, color: c.text),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Flexible(
                              child: Text(
                                track?.title ?? '暂无播放曲目',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: c.text, fontSize: 19, fontWeight: FontWeight.w800),
                              ),
                            ),
                            if (track != null) ...[
                              const SizedBox(width: 8),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                onPressed: () => ctrl.toggleMusicFavorite(track),
                                icon: Icon(
                                  ctrl.isMusicFavorited(track)
                                      ? Icons.favorite_rounded
                                      : Icons.favorite_border_rounded,
                                  color: ctrl.isMusicFavorited(track) ? c.favorite : c.secondary,
                                  size: 20,
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          track != null
                              ? '${track.artist}${track.album.isNotEmpty ? " · ${track.album}" : ""}'
                              : '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: c.secondary, fontSize: 13),
                        ),
                        const SizedBox(height: 16),
                        SliderTheme(
                          data: SliderThemeData(
                            trackHeight: 3.5,
                            activeTrackColor: c.accent,
                            inactiveTrackColor: c.hairline,
                            thumbColor: c.accent,
                            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
                          ),
                          child: Slider(
                            value: ctrl.musicDuration.inMilliseconds > 0
                                ? (ctrl.musicPosition.inMilliseconds / ctrl.musicDuration.inMilliseconds)
                                    .clamp(0.0, 1.0)
                                : 0.0,
                            onChanged: (v) {
                              if (ctrl.musicDuration.inMilliseconds > 0) {
                                ctrl.musicPlayer.seek(
                                  Duration(milliseconds: (v * ctrl.musicDuration.inMilliseconds).round()),
                                );
                              }
                            },
                          ),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(_fmtDur(ctrl.musicPosition),
                                style: TextStyle(color: c.tertiary, fontSize: 11.5, fontFamily: 'Menlo')),
                            Text(_fmtDur(ctrl.musicDuration),
                                style: TextStyle(color: c.tertiary, fontSize: 11.5, fontFamily: 'Menlo')),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              onPressed: ctrl.playPrevMusic,
                              icon: Icon(Icons.skip_previous_rounded, color: c.text, size: 28),
                            ),
                            const SizedBox(width: 14),
                            MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                onTap: () => ctrl.musicPlayer.playOrPause(),
                                child: Container(
                                  width: 52,
                                  height: 52,
                                  decoration: BoxDecoration(color: c.text, shape: BoxShape.circle),
                                  child: Icon(
                                    ctrl.musicPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                    color: c.bg,
                                    size: 28,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            IconButton(
                              onPressed: ctrl.playNextMusic,
                              icon: Icon(Icons.skip_next_rounded, color: c.text, size: 28),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 34),
                Expanded(
                  child: _showQueue
                      ? _buildQueuePane(c, ctrl)
                      : _buildLyricsPane(c, ctrl, lines, transMap, activeIdx),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQueuePane(IdjColors c, AppController ctrl) {
    final queue = ctrl.musicQueue;
    return YMDockSurface(
      radius: 22,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('当前播放队列', style: TextStyle(color: c.text, fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(width: 8),
              Text('${queue.length} 首', style: TextStyle(color: c.secondary, fontSize: 12.5, fontFamily: 'Menlo')),
              const Spacer(),
              YMControlSurface(
                radius: 999,
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                onTap: () => setState(() => _showQueue = false),
                child: Text('切回歌词', style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: queue.isEmpty
                ? Center(child: Text('播放队列为空', style: TextStyle(color: c.secondary, fontSize: 13.5)))
                : ListView.separated(
                    itemCount: queue.length,
                    separatorBuilder: (_, _) => Divider(color: c.hairline, height: 1),
                    itemBuilder: (_, i) {
                      final t = queue[i];
                      final on = ctrl.currentTrack?.uid == t.uid;
                      return MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () => ctrl.playMusicTrack(t, queue: queue),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                            decoration: BoxDecoration(
                              color: on ? c.accent.withValues(alpha: 0.12) : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 28,
                                  child: Text(
                                    '${i + 1}',
                                    style: TextStyle(
                                      color: on ? c.accent : c.tertiary,
                                      fontSize: 12,
                                      fontFamily: 'Menlo',
                                      fontWeight: on ? FontWeight.w800 : FontWeight.w500,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        t.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: on ? c.accent : c.text,
                                          fontSize: 13.5,
                                          fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                                        ),
                                      ),
                                      Text(
                                        t.artist,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(color: c.secondary, fontSize: 11.5),
                                      ),
                                    ],
                                  ),
                                ),
                                if (on) YMCrayonWave(active: ctrl.musicPlaying, width: 22, height: 12),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildLyricsPane(
    IdjColors c,
    AppController ctrl,
    List<(double, String)> lines,
    Map<int, String> transMap,
    int activeIdx,
  ) {
    if (lines.isEmpty) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('逐句同步歌词', style: TextStyle(color: c.accent, fontSize: 22, fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          Text(
            '正在匹配双语同步歌词，或当前曲目为纯音乐；随时可点击右上角「播放队列」切歌，或点左上角「收起」回到刚才浏览的页面。',
            style: TextStyle(color: c.secondary, fontSize: 14.5, height: 1.7),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (ctrl.currentLyricsSource.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text('歌词来源：${ctrl.currentLyricsSource}',
                style: TextStyle(color: c.tertiary, fontSize: 11.5, fontFamily: 'Menlo')),
          ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 20),
            itemCount: lines.length,
            itemBuilder: (_, i) {
              final on = i == activeIdx;
              final trans = transMap[lines[i].$1.round()];
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      lines[i].$2,
                      style: TextStyle(
                        color: on ? c.accent : c.secondary.withValues(alpha: 0.72),
                        fontSize: on ? 22 : 16,
                        fontWeight: on ? FontWeight.w800 : FontWeight.w500,
                      ),
                    ),
                    if (trans != null && trans.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          trans,
                          style: TextStyle(
                            color: on ? c.text.withValues(alpha: 0.85) : c.tertiary,
                            fontSize: on ? 14 : 12.5,
                          ),
                        ),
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

  String _fmtDur(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  List<(double, String)> _parseLrc(String raw) {
    final out = <(double, String)>[];
    final re = RegExp(r'\[(\d+):(\d+(?:\.\d+)?)\](.*)');
    for (final line in raw.split('\n')) {
      final m = re.firstMatch(line.trim());
      if (m != null) {
        final sec = int.parse(m.group(1)!) * 60 + double.parse(m.group(2)!);
        final text = m.group(3)!.trim();
        if (text.isNotEmpty) out.add((sec, text));
      }
    }
    return out;
  }

  Map<int, String> _parseLrcMap(String raw) {
    final out = <int, String>{};
    for (final item in _parseLrc(raw)) {
      out[item.$1.round()] = item.$2;
    }
    return out;
  }
}

class _OverlayVinylDisc extends StatelessWidget {
  final String coverUrl;
  const _OverlayVinylDisc({required this.coverUrl});

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    return Container(
      width: 224,
      height: 224,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: const RadialGradient(
          colors: [Color(0xFF26262C), Color(0xFF0E0E12), Color(0xFF1F1F24), Color(0xFF0A0A0D)],
          stops: [0.35, 0.55, 0.78, 1.0],
        ),
        border: Border.all(color: c.hairline, width: 1.5),
        boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 24, offset: Offset(0, 12))],
      ),
      alignment: Alignment.center,
      child: ClipOval(
        child: coverUrl.isNotEmpty
            ? Image.network(
                coverUrl,
                width: 98,
                height: 98,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Container(
                  width: 98,
                  height: 98,
                  color: c.surface,
                  child: Icon(Icons.music_note_rounded, color: c.accent, size: 38),
                ),
              )
            : Container(
                width: 98,
                height: 98,
                color: c.surface,
                child: Icon(Icons.music_note_rounded, color: c.accent, size: 38),
              ),
      ),
    );
  }
}

class _OverlayTonearmPainter extends CustomPainter {
  final bool playing;
  final Color color;
  const _OverlayTonearmPainter({required this.playing, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width * 0.72, 14);
    canvas.rotate(playing ? 0.24 : -0.08);
    final arm = Paint()
      ..color = color.withValues(alpha: 0.82)
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(-10, 74)
      ..lineTo(-26, 108);
    canvas.drawPath(path, arm);
    canvas.drawCircle(Offset.zero, 8, Paint()..color = color.withValues(alpha: 0.92));
    canvas.drawCircle(const Offset(-26, 108), 4.5, Paint()..color = const Color(0xFFC8F542));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _OverlayTonearmPainter old) =>
      old.playing != playing || old.color != color;
}
