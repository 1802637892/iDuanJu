import 'package:material_ui/material_ui.dart';
import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/doodle_kit.dart';
import '../theme/idj_theme.dart';
import '../theme/skeleton_kit.dart';
import 'detail_actor_screens.dart';

/// Complete 5-Tab Yimeng Serverless Desktop Music Hub (发现 / 排行 / 典藏 / 正在播放 / 音源).
class MusicScreen extends StatefulWidget {
  final AppController ctrl;
  const MusicScreen({super.key, required this.ctrl});

  @override
  State<MusicScreen> createState() => _MusicScreenState();
}

class _MusicScreenState extends State<MusicScreen> with SingleTickerProviderStateMixin {
  late AnimationController _vinylCtrl;
  final _searchCtrl = TextEditingController();
  final _importCtrl = TextEditingController();
  final _nasNameCtrl = TextEditingController(text: '我的 Navidrome');
  final _nasUrlCtrl = TextEditingController();
  final _nasUserCtrl = TextEditingController();
  final _nasPassCtrl = TextEditingController();

  int get _subTab => widget.ctrl.musicSubTab;
  set _subTab(int idx) => widget.ctrl.setMusicSubTab(idx);
  String _chartPlatformFilter = 'all';
  bool _showingSearch = false;
  bool _showNasForm = false;

  // Inline tracklist drawer/view for opened Chart / Playlist / Daily / FM
  String? _openedCollectionTitle;
  String? _openedCollectionSubtitle;
  String? _openedCollectionCover;
  List<MusicTrack>? _openedCollectionTracks;
  bool _loadingCollection = false;

  @override
  void initState() {
    super.initState();
    _vinylCtrl = AnimationController(vsync: this, duration: const Duration(seconds: 18));
    if (widget.ctrl.musicPlaying) _vinylCtrl.repeat();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.ctrl.ensureMusicHubLoaded();
    });
  }

  @override
  void didUpdateWidget(covariant MusicScreen oldWidget) {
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
    _searchCtrl.dispose();
    _importCtrl.dispose();
    _nasNameCtrl.dispose();
    _nasUrlCtrl.dispose();
    _nasUserCtrl.dispose();
    _nasPassCtrl.dispose();
    super.dispose();
  }

  Future<void> _openPlaylist(MusicPlaylist pl) async {
    if (_subTab == 3) _subTab = 0;
    setState(() {
      _openedCollectionTitle = pl.name;
      _openedCollectionSubtitle = pl.subtitle;
      _openedCollectionCover = pl.cover;
      _openedCollectionTracks = pl.tracks.isNotEmpty ? pl.tracks : null;
      _loadingCollection = pl.tracks.isEmpty;
    });
    if (pl.tracks.isEmpty) {
      final fetched = await widget.ctrl.fetchPlaylistTracks(pl);
      if (!mounted) return;
      setState(() {
        _openedCollectionTracks = fetched;
        _loadingCollection = false;
      });
    }
  }

  void _openStaticCollection(String title, String subtitle, String cover, List<MusicTrack> tracks) {
    if (_subTab == 3) _subTab = 0;
    setState(() {
      _openedCollectionTitle = title;
      _openedCollectionSubtitle = subtitle;
      _openedCollectionCover = cover;
      _openedCollectionTracks = tracks;
      _loadingCollection = false;
    });
  }

  void _closeCollection() {
    setState(() {
      _openedCollectionTitle = null;
      _openedCollectionTracks = null;
      _loadingCollection = false;
    });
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
    final sources = ctrl.unifiedMusicSources;

    return Padding(
      padding: const EdgeInsets.fromLTRB(92, 62, 32, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              YMDoodleTab(
                label: '发现',
                active: !_showingSearch && _openedCollectionTitle == null && _subTab == 0,
                onTap: () => setState(() {
                  _showingSearch = false;
                  _openedCollectionTitle = null;
                  _subTab = 0;
                }),
              ),
              const SizedBox(width: 6),
              YMDoodleTab(
                label: '排行',
                active: !_showingSearch && _openedCollectionTitle == null && _subTab == 1,
                onTap: () => setState(() {
                  _showingSearch = false;
                  _openedCollectionTitle = null;
                  _subTab = 1;
                }),
              ),
              const SizedBox(width: 6),
              YMDoodleTab(
                label: '典藏',
                active: !_showingSearch && _openedCollectionTitle == null && _subTab == 2,
                onTap: () => setState(() {
                  _showingSearch = false;
                  _openedCollectionTitle = null;
                  _subTab = 2;
                }),
              ),
              const SizedBox(width: 6),
              YMDoodleTab(
                label: '正在播放',
                active: !_showingSearch && _openedCollectionTitle == null && _subTab == 3,
                onTap: () => setState(() {
                  _showingSearch = false;
                  _openedCollectionTitle = null;
                  _subTab = 3;
                }),
              ),
              const SizedBox(width: 6),
              YMDoodleTab(
                label: '音源 (${sources.length})',
                active: !_showingSearch && _openedCollectionTitle == null && _subTab == 4,
                onTap: () => setState(() {
                  _showingSearch = false;
                  _openedCollectionTitle = null;
                  _subTab = 4;
                }),
              ),
              const Spacer(),
              if (_subTab != 3)
                SizedBox(
                  width: 268,
                  child: YMTextField(
                    controller: _searchCtrl,
                    placeholder: '搜索歌曲、歌手或专辑',
                    leadingIcon: Icons.search_rounded,
                    onSubmitted: (q) {
                      if (q.trim().isEmpty) return;
                      setState(() {
                        _showingSearch = true;
                        _openedCollectionTitle = null;
                      });
                      ctrl.searchMusic(q);
                    },
                  ),
                ),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(
            child: _openedCollectionTitle != null
                ? _buildCollectionView(c, ctrl)
                : _showingSearch
                    ? _buildSearchCatalog(c, ctrl)
                    : switch (_subTab) {
                        0 => _buildDiscoverTab(c, ctrl, sources),
                        1 => _buildChartsTab(c, ctrl),
                        2 => _buildCollectionTab(c, ctrl),
                        3 => _buildVinylStage(c, ctrl),
                        _ => _buildMusicSources(c, ctrl, sources),
                      },
          ),
        ],
      ),
    );
  }

  // ==================== 0. 发现 (Discover) ====================

  Widget _buildDiscoverTab(IdjColors c, AppController ctrl, List<UnifiedMusicSource> sources) {
    if (sources.isEmpty) {
      return _buildNoMusicSourceEmpty(c);
    }
    if (ctrl.loadingMusicHub && ctrl.musicPlaylists.isEmpty && ctrl.musicDailyTracks.isEmpty) {
      return LayoutBuilder(
        builder: (_, box) {
          final cols = box.maxWidth >= 1200 ? 6 : (box.maxWidth >= 900 ? 5 : 4);
          return YMMusicDiscoverSkeleton(columns: cols);
        },
      );
    }

    final dailyCover = ctrl.musicDailyTracks.firstOrNull?.cover ?? '';
    final fmCover = ctrl.musicFmTracks.firstOrNull?.cover ?? '';
    final now = DateTime.now();

    return LayoutBuilder(
      builder: (context, box) {
        final cols = box.maxWidth >= 1200 ? 6 : (box.maxWidth >= 900 ? 5 : 4);
        return CustomScrollView(
          slivers: [
            // Top Hero Row: Daily Rec + Personal FM + Perforated `今日乐签`
            SliverToBoxAdapter(
              child: Row(
                children: [
                  Expanded(
                    flex: 34,
                    child: _MusicHeroCard(
                      kicker: '${now.month}月${now.day}日 · 每日推荐',
                      title: ctrl.musicDailyTracks.isNotEmpty
                          ? '今日专属 ${ctrl.musicDailyTracks.length} 首'
                          : '每日精选推荐',
                      subtitle: ctrl.musicDailyTracks.take(2).map((t) => t.title).join(' · '),
                      coverUrl: dailyCover,
                      accentColor: c.accent,
                      onPlay: () {
                        if (ctrl.musicDailyTracks.isNotEmpty) {
                          ctrl.playMusicTrack(ctrl.musicDailyTracks.first, queue: ctrl.musicDailyTracks);
                        }
                      },
                      onTap: () {
                        if (ctrl.musicDailyTracks.isNotEmpty) {
                          _openStaticCollection(
                            '每日推荐',
                            '共 ${ctrl.musicDailyTracks.length} 首 · 每日更新',
                            dailyCover,
                            ctrl.musicDailyTracks,
                          );
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    flex: 32,
                    child: _MusicHeroCard(
                      kicker: '漫游电台',
                      title: ctrl.musicFmLabel,
                      subtitle: ctrl.musicFmTracks.isNotEmpty
                          ? ctrl.musicFmTracks.take(2).map((t) => '${t.title} - ${t.artist}').join(' · ')
                          : '随心播放你的私人频段',
                      coverUrl: fmCover,
                      accentColor: c.accentWarm,
                      onPlay: () {
                        if (ctrl.musicFmTracks.isNotEmpty) {
                          ctrl.playMusicTrack(ctrl.musicFmTracks.first, queue: ctrl.musicFmTracks);
                        }
                      },
                      onTap: () {
                        if (ctrl.musicFmTracks.isNotEmpty) {
                          _openStaticCollection(
                            ctrl.musicFmLabel,
                            '私人频段 · ${ctrl.musicFmTracks.length} 首',
                            fmCover,
                            ctrl.musicFmTracks,
                          );
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    flex: 34,
                    child: SizedBox(
                      height: 156,
                      child: YMTicketStub(
                        tag: '今日乐签',
                        quote: ctrl.currentTrack != null
                            ? '「${ctrl.currentTrack!.title}」正在唱机旋转'
                            : '「好歌不必等，点开歌单就能听」',
                        subtitle: ctrl.currentTrack != null
                            ? '${ctrl.currentTrack!.artist}  ·  ${ctrl.currentAudioQuality.isNotEmpty ? ctrl.currentAudioQuality : ctrl.currentTrack!.platform}'
                            : '已接入 ${sources.where((s) => s.enabled).length} 个在线音源 · 自动跨源无损补全',
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Recommended Playlists Section
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 26, bottom: 14),
                child: YMDoodleSectionHeader(
                  title: '推荐歌单',
                  note: '${ctrl.musicPlaylists.length} 个精选歌单',
                  trailing: YMControlSurface(
                    radius: 999,
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    onTap: () => ctrl.ensureMusicHubLoaded(force: true),
                    child: Center(child: Text('刷新', style: TextStyle(color: c.secondary, fontSize: 12))),
                  ),
                ),
              ),
            ),

            SliverPadding(
              padding: const EdgeInsets.only(bottom: 92),
              sliver: SliverGrid(
                delegate: SliverChildBuilderDelegate(
                  (_, i) {
                    final pl = ctrl.musicPlaylists[i];
                    return _PlaylistTile(playlist: pl, onTap: () => _openPlaylist(pl));
                  },
                  childCount: ctrl.musicPlaylists.length,
                ),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  crossAxisSpacing: 16,
                  mainAxisSpacing: 20,
                  childAspectRatio: 0.76,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  // ==================== 1. 排行 (Charts) ====================

  Widget _buildChartsTab(IdjColors c, AppController ctrl) {
    if (ctrl.loadingMusicHub && ctrl.musicCharts.isEmpty) {
      return const YMMusicChartsSkeleton();
    }
    if (ctrl.musicCharts.isEmpty) {
      return _buildNoMusicSourceEmpty(c);
    }

    final platforms = <String>{'all', ...ctrl.musicCharts.map((e) => e.pluginName)}.toList();
    final shown = _chartPlatformFilter == 'all'
        ? ctrl.musicCharts
        : ctrl.musicCharts.where((e) => e.pluginName == _chartPlatformFilter).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 34,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: platforms.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final p = platforms[i];
              final on = _chartPlatformFilter == p;
              return YMControlSurface(
                radius: 999,
                focused: on,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                onTap: () => setState(() => _chartPlatformFilter = p),
                child: Text(
                  p == 'all' ? '全部平台 (${ctrl.musicCharts.length})' : p,
                  style: TextStyle(
                    color: on ? c.accent : c.secondary,
                    fontSize: 12.5,
                    fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 16),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.only(bottom: 92),
            itemCount: shown.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: 16,
              mainAxisSpacing: 14,
              mainAxisExtent: 142,
            ),
            itemBuilder: (_, i) {
              final chart = shown[i];
              return _ChartCard(
                chart: chart,
                onTap: () => _openStaticCollection(
                  chart.name,
                  '${chart.pluginName} · ${chart.updatedLabel} · ${chart.tracks.length} 首',
                  chart.covers.firstOrNull ?? '',
                  chart.tracks,
                ),
                onPlayFirst: () {
                  if (chart.tracks.isNotEmpty) {
                    ctrl.playMusicTrack(chart.tracks.first, queue: chart.tracks);
                  }
                },
              );
            },
          ),
        ),
      ],
    );
  }

  // ==================== 2. 典藏 (Favorites + Cloud Playlists) ====================

  Widget _buildCollectionTab(IdjColors c, AppController ctrl) {
    final netease = ctrl.unifiedMusicSources.where((s) => s.supportsQrLogin).firstOrNull;
    return ListView(
      padding: const EdgeInsets.only(bottom: 92),
      children: [
        YMDoodleSectionHeader(
          title: '我喜欢的音乐',
          note: '${ctrl.musicFavorites.length} 首',
          trailing: ctrl.musicFavorites.isNotEmpty
              ? YMControlSurface(
                  radius: 999,
                  focused: true,
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  onTap: () {
                    ctrl.playMusicTrack(ctrl.musicFavorites.first, queue: ctrl.musicFavorites);
                  },
                  child: Center(child: Text('播放全部', style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700))),
                )
              : null,
        ),
        const SizedBox(height: 12),
        if (ctrl.musicFavorites.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 22),
            child: Text('点击任意歌曲右侧 ♥ 即可收入你的桌面音乐典藏', style: TextStyle(color: c.secondary, fontSize: 13)),
          )
        else
          ...ctrl.musicFavorites.map((t) => _MusicTrackRowTile(
                track: t,
                active: ctrl.currentTrack?.uid == t.uid,
                favorited: true,
                onTap: () {
                  ctrl.playMusicTrack(t, queue: ctrl.musicFavorites);
                },
                onToggleFav: () => ctrl.toggleMusicFavorite(t),
              )),
        const SizedBox(height: 26),
        YMDoodleSectionHeader(
          title: '云端歌单',
          note: ctrl.musicCloudPlaylists.isNotEmpty ? '${ctrl.musicCloudPlaylists.length} 个' : '登录后同步',
          trailing: (netease != null && netease.profile == null)
              ? YMControlSurface(
                  radius: 999,
                  focused: true,
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  onTap: () => showDialog(
                    context: context,
                    builder: (_) => QrLoginDialog(ctrl: ctrl, pluginId: netease.id, pluginName: netease.name),
                  ),
                  child: Center(child: Text('扫码登录${netease.name}', style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700))),
                )
              : null,
        ),
        const SizedBox(height: 12),
        if (ctrl.musicCloudPlaylists.isEmpty)
          Text('在「音源」登录网易云音乐账号后，你的云端红心歌单与日推将自动同步到此处。',
              style: TextStyle(color: c.secondary, fontSize: 13))
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: ctrl.musicCloudPlaylists.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 5,
              crossAxisSpacing: 16,
              mainAxisSpacing: 18,
              childAspectRatio: 0.76,
            ),
            itemBuilder: (_, i) => _PlaylistTile(
              playlist: ctrl.musicCloudPlaylists[i],
              onTap: () => _openPlaylist(ctrl.musicCloudPlaylists[i]),
            ),
          ),
      ],
    );
  }

  // ==================== 3. 正在播放 (33⅓ rpm Vinyl Stage) ====================

  Widget _buildVinylStage(IdjColors c, AppController ctrl) {
    final track = ctrl.currentTrack;
    final lines = _parseLrc(ctrl.currentLyricsLrc);
    final transMap = _parseLrcMap(ctrl.currentLyricsTrans);
    final posSec = ctrl.musicPosition.inMilliseconds / 1000.0;
    int activeIdx = 0;
    for (int i = 0; i < lines.length; i++) {
      if (posSec >= lines[i].$1) activeIdx = i;
    }

    return Row(
      children: [
        SizedBox(
          width: 400,
          child: Column(
            children: [
              Expanded(
                child: YMDockSurface(
                  radius: 22,
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 244,
                        height: 244,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            RotationTransition(
                              turns: _vinylCtrl,
                              child: _VinylDisc(coverUrl: track?.cover ?? ''),
                            ),
                            Positioned(
                              top: 4,
                              right: 10,
                              child: CustomPaint(
                                size: const Size(60, 142),
                                painter: _TonearmPainter(playing: ctrl.musicPlaying, color: c.text),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(
                              track?.title ?? '前往「发现」或「排行」挑一首歌开始聆听',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: c.text, fontSize: 18, fontWeight: FontWeight.w800),
                            ),
                          ),
                          if (track != null) ...[
                            const SizedBox(width: 8),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed: () => ctrl.toggleMusicFavorite(track),
                              icon: Icon(
                                ctrl.isMusicFavorited(track) ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                                color: ctrl.isMusicFavorited(track) ? c.favorite : c.secondary,
                                size: 20,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        track != null
                            ? '${track.artist}${track.album.isNotEmpty ? " · ${track.album}" : ""}'
                            : '已集成 5 平台聚合、自动跨源换源与本地唱机',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.secondary, fontSize: 13),
                      ),
                      if (ctrl.currentAudioQuality.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          ctrl.currentAudioQuality,
                          style: TextStyle(color: c.accent, fontSize: 11.5, fontWeight: FontWeight.w700, fontFamily: 'Menlo'),
                        ),
                      ],
                      const SizedBox(height: 12),
                      SliderTheme(
                        data: SliderThemeData(
                          trackHeight: 3,
                          activeTrackColor: c.accent,
                          inactiveTrackColor: c.hairline,
                          thumbColor: c.accent,
                          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                        ),
                        child: Slider(
                          value: ctrl.musicDuration.inMilliseconds > 0
                              ? (ctrl.musicPosition.inMilliseconds / ctrl.musicDuration.inMilliseconds).clamp(0.0, 1.0)
                              : 0.0,
                          onChanged: (v) {
                            if (ctrl.musicDuration.inMilliseconds > 0) {
                              ctrl.musicPlayer.seek(Duration(milliseconds: (v * ctrl.musicDuration.inMilliseconds).round()));
                            }
                          },
                        ),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(_fmtDur(ctrl.musicPosition), style: TextStyle(color: c.tertiary, fontSize: 11, fontFamily: 'Menlo')),
                          Text(_fmtDur(ctrl.musicDuration), style: TextStyle(color: c.tertiary, fontSize: 11, fontFamily: 'Menlo')),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            onPressed: ctrl.playPrevMusic,
                            icon: Icon(Icons.skip_previous_rounded, color: c.text, size: 26),
                          ),
                          const SizedBox(width: 12),
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => ctrl.musicPlayer.playOrPause(),
                              child: Container(
                                width: 48,
                                height: 48,
                                decoration: BoxDecoration(color: c.text, shape: BoxShape.circle),
                                child: Icon(
                                  ctrl.musicPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                  color: c.bg,
                                  size: 26,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          IconButton(
                            onPressed: ctrl.playNextMusic,
                            icon: Icon(Icons.skip_next_rounded, color: c.text, size: 26),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (ctrl.musicQueue.length > 1) ...[
                const SizedBox(height: 12),
                YMControlSurface(
                  radius: 14,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  onTap: () => _openStaticCollection(
                    '当前播放队列',
                    '共 ${ctrl.musicQueue.length} 首',
                    track?.cover ?? '',
                    ctrl.musicQueue,
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.queue_music_rounded, size: 17, color: c.accent),
                      const SizedBox(width: 8),
                      Text('当前队列 (${ctrl.musicQueueIndex + 1}/${ctrl.musicQueue.length})',
                          style: TextStyle(color: c.text, fontSize: 12.5, fontWeight: FontWeight.w600)),
                      const Spacer(),
                      Text('查看全部 →', style: TextStyle(color: c.secondary, fontSize: 12)),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 34),
        // Right: Synced Lyrics + Translation Stage
        Expanded(
          child: lines.isEmpty
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('逐句同步歌词', style: TextStyle(color: c.accent, fontSize: 22, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 10),
                    Text(
                      '播放歌曲后优先从 QQ / 网易云 / 酷狗 / 汽水原生音源匹配双语歌词，缺失时自动回退公网 LRCLIB。',
                      style: TextStyle(color: c.secondary, fontSize: 14.5, height: 1.7),
                    ),
                  ],
                )
              : Column(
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
                ),
        ),
      ],
    );
  }

  // ==================== 4. 音源管理 (Unified Sources + NAS + QR Login) ====================

  Widget _buildMusicSources(IdjColors c, AppController ctrl, List<UnifiedMusicSource> sources) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 92),
      children: [
        Row(
          children: [
            Expanded(
              child: YMTextField(
                controller: _importCtrl,
                placeholder: '粘贴订阅地址 / MusicFree plugins.json / 洛雪自定义源 .js 链接',
                leadingIcon: Icons.library_music_rounded,
                onSubmitted: (v) async {
                  await ctrl.importUrlSmart(v);
                  _importCtrl.clear();
                },
              ),
            ),
            const SizedBox(width: 10),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () async {
                  await ctrl.importUrlSmart(_importCtrl.text);
                  _importCtrl.clear();
                },
                child: Container(
                  height: 42,
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(14)),
                  child: Text('导入音源', style: TextStyle(color: c.onAccent, fontSize: 13.5, fontWeight: FontWeight.w800)),
                ),
              ),
            ),
            const SizedBox(width: 10),
            YMControlSurface(
              radius: 14,
              height: 42,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              focused: _showNasForm,
              onTap: () => setState(() => _showNasForm = !_showNasForm),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.dns_rounded, size: 16, color: c.accent),
                  const SizedBox(width: 6),
                  Text('添加 Navidrome NAS', style: TextStyle(color: c.text, fontSize: 13, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ],
        ),
        if (_showNasForm) ...[
          const SizedBox(height: 14),
          YMDockSurface(
            radius: 16,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('直连个人 Navidrome (OpenSubsonic) 音乐库', style: TextStyle(color: c.text, fontSize: 14, fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: YMTextField(controller: _nasNameCtrl, placeholder: '名称')),
                    const SizedBox(width: 10),
                    Expanded(flex: 2, child: YMTextField(controller: _nasUrlCtrl, placeholder: '服务器地址 (https://music.example.com)', mono: true)),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: YMTextField(controller: _nasUserCtrl, placeholder: '用户名')),
                    const SizedBox(width: 10),
                    Expanded(child: YMTextField(controller: _nasPassCtrl, placeholder: '密码', obscureText: true)),
                    const SizedBox(width: 10),
                    YMControlSurface(
                      radius: 12,
                      focused: true,
                      height: 42,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      onTap: () async {
                        if (_nasUrlCtrl.text.trim().isEmpty) return;
                        await ctrl.addNavidromeNas(
                          name: _nasNameCtrl.text,
                          serverUrl: _nasUrlCtrl.text,
                          username: _nasUserCtrl.text,
                          password: _nasPassCtrl.text,
                        );
                        setState(() => _showNasForm = false);
                      },
                      child: Center(child: Text('保存连接', style: TextStyle(color: c.accent, fontSize: 13, fontWeight: FontWeight.w700))),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 20),
        YMDoodleSectionHeader(title: '已接入音乐源', note: '${sources.length} 个'),
        const SizedBox(height: 10),
        if (sources.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Center(
              child: Text('暂无已安装音乐源（支持订阅源一键导入、拖拽 .js 或添加个人 Navidrome NAS）',
                  style: TextStyle(color: c.secondary, fontSize: 13.5)),
            ),
          )
        else
          ...sources.map((s) {
            return Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.hairline))),
              child: Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: s.enabled ? c.accent : c.tertiary,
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
                            Text(s.name, style: TextStyle(color: c.text, fontSize: 14.5, fontWeight: FontWeight.w700)),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: c.surface,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(s.protocolLabel, style: TextStyle(color: c.secondary, fontSize: 11, fontWeight: FontWeight.w600)),
                            ),
                            if (s.profile != null) ...[
                              const SizedBox(width: 8),
                              Text('已登录：${s.profile!.nickname}',
                                  style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w600)),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'v${s.version}  ·  ${s.capabilities.take(8).join(", ")}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: c.secondary, fontSize: 11.5, fontFamily: 'Menlo'),
                        ),
                      ],
                    ),
                  ),
                  if (s.supportsQrLogin) ...[
                    if (s.profile != null)
                      YMControlSurface(
                        radius: 999,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        onTap: () => ctrl.logoutAccount(s.id),
                        child: Text('退出账号', style: TextStyle(color: c.secondary, fontSize: 12)),
                      )
                    else
                      YMControlSurface(
                        radius: 999,
                        focused: true,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        onTap: () => showDialog(
                          context: context,
                          builder: (_) => QrLoginDialog(ctrl: ctrl, pluginId: s.id, pluginName: s.name),
                        ),
                        child: Text('扫码登录', style: TextStyle(color: c.accent, fontSize: 12, fontWeight: FontWeight.w700)),
                      ),
                    const SizedBox(width: 10),
                  ],
                  YMToggleSwitch(
                    value: s.enabled,
                    onChanged: (v) async {
                      await ctrl.core?.invoke('music.toggle', {'id': s.id, 'enabled': v});
                      await ctrl.refreshSnapshot();
                      ctrl.musicHubLoaded = false;
                    },
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () async {
                      await ctrl.core?.invoke('music.remove', {'id': s.id});
                      await ctrl.refreshSnapshot();
                      ctrl.musicHubLoaded = false;
                    },
                    icon: Icon(Icons.delete_outline_rounded, color: c.secondary, size: 18),
                  ),
                ],
              ),
            );
          }),
      ],
    );
  }

  // ==================== Inline Search Results & Opened Playlist/Chart ====================

  Widget _buildSearchCatalog(IdjColors c, AppController ctrl) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            YMControlSurface(
              radius: 999,
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              onTap: () => setState(() => _showingSearch = false),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.arrow_back_rounded, size: 14, color: c.text),
                  const SizedBox(width: 5),
                  Text('返回', style: TextStyle(color: c.text, fontSize: 12.5)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Text('搜索结果 · ${ctrl.musicResults.length} 首',
                style: TextStyle(color: c.text, fontSize: 15, fontWeight: FontWeight.w700)),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: ctrl.searchingMusic
              ? const YMMusicTrackListSkeleton()
              : ctrl.musicResults.isEmpty
                  ? Center(child: Text('未找到匹配歌曲', style: TextStyle(color: c.secondary, fontSize: 14)))
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 92),
                      itemCount: ctrl.musicResults.length,
                      itemBuilder: (_, i) {
                        final t = ctrl.musicResults[i];
                        return _MusicTrackRowTile(
                          track: t,
                          index: i + 1,
                          active: ctrl.currentTrack?.uid == t.uid,
                          favorited: ctrl.isMusicFavorited(t),
                          onTap: () {
                            ctrl.playMusicTrack(t, queue: ctrl.musicResults);
                          },
                          onToggleFav: () => ctrl.toggleMusicFavorite(t),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  Widget _buildCollectionView(IdjColors c, AppController ctrl) {
    final tracks = _openedCollectionTracks ?? const <MusicTrack>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            YMControlSurface(
              radius: 999,
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              onTap: _closeCollection,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.arrow_back_rounded, size: 15, color: c.text),
                  const SizedBox(width: 5),
                  Text('返回', style: TextStyle(color: c.text, fontSize: 12.5, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
            const SizedBox(width: 14),
            if (_openedCollectionCover != null && _openedCollectionCover!.isNotEmpty) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.network(_openedCollectionCover!, width: 44, height: 44, fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const SizedBox.shrink()),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_openedCollectionTitle ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.text, fontSize: 17, fontWeight: FontWeight.w800)),
                  if (_openedCollectionSubtitle != null)
                    Text(_openedCollectionSubtitle!, style: TextStyle(color: c.secondary, fontSize: 12)),
                ],
              ),
            ),
            if (tracks.isNotEmpty)
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () {
                    ctrl.playMusicTrack(tracks.first, queue: tracks);
                  },
                  child: Container(
                    height: 36,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(999)),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.play_arrow_rounded, color: c.onAccent, size: 18),
                        const SizedBox(width: 4),
                        Text('播放全部 (${tracks.length})',
                            style: TextStyle(color: c.onAccent, fontSize: 13, fontWeight: FontWeight.w800)),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 14),
        Expanded(
          child: _loadingCollection
              ? const YMMusicTrackListSkeleton()
              : tracks.isEmpty
                  ? Center(child: Text('暂无歌曲列表', style: TextStyle(color: c.secondary, fontSize: 14)))
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 92),
                      itemCount: tracks.length,
                      itemBuilder: (_, i) {
                        final t = tracks[i];
                        return _MusicTrackRowTile(
                          track: t,
                          index: i + 1,
                          active: ctrl.currentTrack?.uid == t.uid,
                          favorited: ctrl.isMusicFavorited(t),
                          onTap: () {
                            ctrl.playMusicTrack(t, queue: tracks);
                          },
                          onToggleFav: () => ctrl.toggleMusicFavorite(t),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  Widget _buildNoMusicSourceEmpty(IdjColors c) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.music_note_rounded, size: 42, color: c.tertiary),
          const SizedBox(height: 12),
          Text('尚未安装音乐插件或音源', style: TextStyle(color: c.text, fontSize: 17, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text('可在「音源」导入插件订阅、MusicFree / 洛雪 JS 或添加个人 Navidrome NAS',
              style: TextStyle(color: c.secondary, fontSize: 13)),
          const SizedBox(height: 18),
          YMControlSurface(
            radius: 999,
            focused: true,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            onTap: () => setState(() => _subTab = 4),
            child: Text('前往音源设置', style: TextStyle(color: c.accent, fontSize: 13.5, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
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

// ==================== Sub-Widgets ====================

class _MusicHeroCard extends StatelessWidget {
  final String kicker;
  final String title;
  final String subtitle;
  final String coverUrl;
  final Color accentColor;
  final VoidCallback onPlay;
  final VoidCallback onTap;

  const _MusicHeroCard({
    required this.kicker,
    required this.title,
    required this.subtitle,
    required this.coverUrl,
    required this.accentColor,
    required this.onPlay,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: SizedBox(
            height: 156,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (coverUrl.isNotEmpty)
                  Image.network(coverUrl, fit: BoxFit.cover, errorBuilder: (_, _, _) => Container(color: c.surface))
                else
                  Container(color: c.surface),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: [
                        Colors.black.withValues(alpha: 0.86),
                        Colors.black.withValues(alpha: 0.56),
                        Colors.black.withValues(alpha: 0.35),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(kicker, style: TextStyle(color: accentColor, fontSize: 11.5, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 6),
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xCCFFFFFF), fontSize: 12),
                      ),
                      const Spacer(),
                      Row(
                        children: [
                          GestureDetector(
                            onTap: onPlay,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                              decoration: BoxDecoration(
                                color: accentColor,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: const [
                                  Icon(Icons.play_arrow_rounded, color: Color(0xFF0A0A0C), size: 16),
                                  SizedBox(width: 4),
                                  Text('立即聆听', style: TextStyle(color: Color(0xFF0A0A0C), fontSize: 12, fontWeight: FontWeight.w800)),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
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

class _PlaylistTile extends StatefulWidget {
  final MusicPlaylist playlist;
  final VoidCallback onTap;

  const _PlaylistTile({required this.playlist, required this.onTap});

  @override
  State<_PlaylistTile> createState() => _PlaylistTileState();
}

class _PlaylistTileState extends State<_PlaylistTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    final pl = widget.playlist;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (pl.cover.isNotEmpty)
                      Image.network(pl.cover, fit: BoxFit.cover, errorBuilder: (_, _, _) => Container(color: c.surface))
                    else
                      Container(
                        color: c.surface,
                        alignment: Alignment.center,
                        child: Icon(Icons.album_rounded, color: c.tertiary, size: 32),
                      ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 44,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, Colors.black.withValues(alpha: 0.86)],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 8,
                      right: 8,
                      bottom: 6,
                      child: Row(
                        children: [
                          Text(pl.pluginName,
                              style: const TextStyle(color: Color(0xDDFFFFFF), fontSize: 10.5, fontWeight: FontWeight.w600)),
                          const Spacer(),
                          if (pl.playCountText.isNotEmpty)
                            Text(pl.playCountText,
                                style: const TextStyle(color: Color(0xCCFFFFFF), fontSize: 10.5, fontFamily: 'Menlo')),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 36,
              child: Text(
                pl.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _hovered ? c.accent : c.text,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  height: 1.32,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChartCard extends StatelessWidget {
  final MusicChart chart;
  final VoidCallback onTap;
  final VoidCallback onPlayFirst;

  const _ChartCard({required this.chart, required this.onTap, required this.onPlayFirst});

  Color _medal(int idx) => switch (idx) {
        0 => const Color(0xFFFFD166),
        1 => const Color(0xFFD0D5DD),
        _ => const Color(0xFFE08E5A),
      };

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    final cover = chart.covers.firstOrNull ?? '';
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: YMDockSurface(
          radius: 18,
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: cover.isNotEmpty
                        ? Image.network(cover, width: 108, height: 108, fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => _ChartFallbackCover(title: chart.name))
                        : _ChartFallbackCover(title: chart.name),
                  ),
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: GestureDetector(
                      onTap: onPlayFirst,
                      child: Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
                        child: Icon(Icons.play_arrow_rounded, color: c.onAccent, size: 18),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(chart.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: c.text, fontSize: 15.5, fontWeight: FontWeight.w800)),
                        ),
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 106),
                          child: Text(
                            chart.pluginName.replaceAll('全平台音乐目录（洛雪伴侣）', '全平台目录'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: c.accent, fontSize: 11, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ...chart.tracks.take(3).toList().asMap().entries.map((entry) {
                      final i = entry.key;
                      final t = entry.value;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 16,
                              child: Text('${i + 1}',
                                  style: TextStyle(color: _medal(i), fontSize: 12, fontWeight: FontWeight.w800, fontFamily: 'Menlo')),
                            ),
                            Expanded(
                              child: Text(
                                '${t.title} - ${t.artist}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: c.secondary, fontSize: 12.2),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MusicTrackRowTile extends StatelessWidget {
  final MusicTrack track;
  final int? index;
  final bool active;
  final bool favorited;
  final VoidCallback onTap;
  final VoidCallback onToggleFav;

  const _MusicTrackRowTile({
    required this.track,
    this.index,
    required this.active,
    required this.favorited,
    required this.onTap,
    required this.onToggleFav,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
          decoration: BoxDecoration(
            color: active ? c.accentSoft : Colors.transparent,
            borderRadius: active ? BorderRadius.circular(10) : null,
            border: Border(bottom: BorderSide(color: c.hairline)),
          ),
          child: Row(
            children: [
              if (index != null)
                SizedBox(
                  width: 30,
                  child: Text(
                    '$index',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: active ? c.accent : c.tertiary,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      fontFamily: 'Menlo',
                    ),
                  ),
                ),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: track.cover.isNotEmpty
                    ? Image.network(track.cover, width: 42, height: 42, fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Container(width: 42, height: 42, color: c.surface))
                    : Container(
                        width: 42,
                        height: 42,
                        color: c.surface,
                        child: Icon(Icons.music_note_rounded, color: c.secondary, size: 18),
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: active ? c.accent : c.text,
                        fontSize: 14,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${track.artist}${track.album.isNotEmpty ? " · ${track.album}" : ""}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.secondary, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Text(track.platform, style: TextStyle(color: c.tertiary, fontSize: 11.5)),
              const SizedBox(width: 8),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: onToggleFav,
                icon: Icon(
                  favorited ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                  color: favorited ? c.favorite : c.tertiary,
                  size: 18,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VinylDisc extends StatelessWidget {
  final String coverUrl;
  const _VinylDisc({required this.coverUrl});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 236,
      height: 236,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: const RadialGradient(
          colors: [Color(0xFF1F2024), Color(0xFF0C0C0E), Color(0xFF17181C), Color(0xFF09090B)],
          stops: [0.28, 0.52, 0.78, 1.0],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12), width: 1.5),
      ),
      alignment: Alignment.center,
      child: Container(
        width: 92,
        height: 92,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: Colors.black, width: 3),
        ),
        child: ClipOval(
          child: coverUrl.isNotEmpty
              ? Image.network(coverUrl, fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const Icon(Icons.music_note_rounded, color: Color(0xFFC8F542), size: 30))
              : Container(
                  color: const Color(0xFF1E1F24),
                  alignment: Alignment.center,
                  child: const Icon(Icons.music_note_rounded, color: Color(0xFFC8F542), size: 32),
                ),
        ),
      ),
    );
  }
}

class _TonearmPainter extends CustomPainter {
  final bool playing;
  final Color color;
  const _TonearmPainter({required this.playing, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width * 0.72, 12);
    canvas.rotate(playing ? 0.34 : 0.06);
    final p = Paint()
      ..color = color.withValues(alpha: 0.78)
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(Offset.zero, 7, Paint()..color = color.withValues(alpha: 0.35));
    canvas.drawLine(Offset.zero, const Offset(-14, 82), p);
    canvas.drawLine(const Offset(-14, 82), const Offset(-28, 108), p);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TonearmPainter old) => old.playing != playing || old.color != color;
}

class _ChartFallbackCover extends StatelessWidget {
  final String title;
  const _ChartFallbackCover({required this.title});

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
    final ch = title.isNotEmpty ? title.substring(0, 1) : '榜';
    return Container(
      width: 108,
      height: 108,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c.accent.withValues(alpha: 0.28), const Color(0xFF17171D)],
        ),
      ),
      alignment: Alignment.center,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(ch, style: TextStyle(color: c.accent, fontSize: 32, fontWeight: FontWeight.w900)),
          const SizedBox(height: 2),
          Text('TOP CHART', style: TextStyle(color: c.secondary, fontSize: 9, fontFamily: 'Menlo', letterSpacing: 1)),
        ],
      ),
    );
  }
}
