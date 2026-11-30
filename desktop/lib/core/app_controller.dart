import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';
import 'ffi_bridge.dart';
import 'models.dart';

enum NavTab { home, discover, player, tvbox, comic, music, plugins }

/// Central application controller bridging Flutter UI, `media_kit` (`libmpv`), `window_manager`, and Rust `idj_core`.
class AppController extends ChangeNotifier {
  IdjCoreBridge? core;
  bool initialized = false;
  String? bootError;

  // Navigation & shell state
  NavTab activeTab = NavTab.home;
  NavTab _returnTab = NavTab.home;
  bool railExpanded = false;
  bool commandPaletteOpen = false;
  bool miniDramaWindowMode = false;
  bool floatingVideoActive = false;
  bool musicNowPlayingOpen = false;
  int musicSubTab = 0; // 0: 发现, 1: 排行, 2: 典藏, 3: 正在播放, 4: 音源
  Rect? _savedWindowBounds;
  String? toastMessage;
  Timer? _toastTimer;
  String? _activeStreamUrl;
  Map<String, String> _activeStreamHeaders = const {};
  static const MethodChannel _floatingChannel = MethodChannel('app.iduanju/floating_player');

  // Overlay Detail & Actor Profile pages (preserves underlying tab scroll position)
  MediaDetail? inspectingDetail;
  bool loadingDetail = false;
  String? detailError;
  ActorProfileResult? inspectingActor;
  bool loadingActor = false;
  String? actorError;

  // Snapshot data from Rust `idj_core` (zero built-in plugins on clean start)
  List<InstalledPlugin> plugins = [];
  List<PluginSubscription> subscriptions = [];
  List<MusicPluginConfig> musicPlugins = [];
  List<MacCmsSite> maccmsSites = [];
  List<LivePlaylistSource> liveSources = [];
  List<WatchProgress> history = [];
  List<FavoriteMedia> favorites = [];
  List<MusicTrack> musicFavorites = [];
  Map<String, PluginAccountProfile> accountProfiles = {};
  AppSettings settings = const AppSettings();
  List<CoreLogEntry> logs = [];

  // Home feed state (supports grouped categories like `全部·热播` / `真人剧·热播` + pagination)
  String? activeSourceId;
  List<CategoryDef> homeCategories = [];
  String? activeHomeGroup;
  String? activeCategoryId;
  List<MediaItem> homeItems = [];
  int homePage = 1;
  int homeOffset = 0;
  String? homeSessionId;
  bool homeHasMore = false;
  bool loadingHome = false;
  bool loadingMoreHome = false;
  String? homeError;

  // Discover (`找剧`: 榜单 / 筛选找片 / 剧星榜)
  int discoverMode = 0; // 0: 榜单, 1: 筛选找片, 2: 剧星榜
  String? discoverPluginId;
  List<CategoryDef> discoverCategories = [];
  String? discoverRankGroup;
  String? discoverRankCatId;
  List<MediaItem> discoverRankItems = [];
  int discoverRankPage = 1;
  int discoverRankOffset = 0;
  String? discoverRankSessionId;
  bool discoverRankHasMore = false;
  bool loadingDiscoverRank = false;

  // Multi-row filter panel (`filterPanel`)
  String? filterPluginId;
  List<FilterRow> filterRows = [];
  Map<String, String> selectedFilters = {}; // row.type -> option.id
  List<MediaItem> filterItems = [];
  int filterOffset = 0;
  String? filterSessionId;
  bool filterHasMore = false;
  bool loadingFilter = false;

  // People Rank (`剧星榜`)
  String? actorRankPluginId;
  List<RankedActorItem> rankedActors = [];
  String actorRankDate = '';
  String actorGenderFilter = 'all'; // all | female | male
  int actorRankOffset = 0;
  String actorRankSessionId = '';
  bool actorRankHasMore = true;
  bool loadingActorRank = false;
  int _actorRankGen = 0;

  // Video Player (`media_kit` / `libmpv`) state
  late final Player videoPlayer;
  late final VideoController videoController;
  MediaDetail? activeDetail;
  int activeLineIndex = 0;
  int activeEpisodeIndex = 0;
  PlayResult? activePlayResult;
  int activeStreamIndex = 0;
  bool verticalDramaMode = false;
  bool playerDrawerOpen = true;
  double playbackSpeed = 1.0;
  bool loadingPlayer = false;
  String? playerError;
  String? activeLiveChannelTitle;

  // Comic Reader state
  MediaDetail? activeComic;
  int activeComicChapterIndex = 0;
  List<ComicImageItem> comicImages = [];
  bool comicDualPage = true;
  bool comicRtl = true;
  bool loadingComic = false;

  // Yimeng Music (`media_kit` audio engine + Unified 5-source Music Hub)
  late final Player musicPlayer;
  bool musicHubLoaded = false;
  bool loadingMusicHub = false;
  List<MusicChart> musicCharts = [];
  List<MusicPlaylist> musicPlaylists = [];
  List<MusicPlaylist> musicCloudPlaylists = [];
  List<MusicTrack> musicDailyTracks = [];
  List<MusicTrack> musicFmTracks = [];
  String musicFmLabel = '私人 FM';
  List<MusicTrack> musicResults = [];
  List<MusicTrack> musicQueue = [];
  int musicQueueIndex = -1;
  MusicTrack? currentTrack;
  String currentAudioQuality = '';
  String currentAudioSource = '';
  bool musicPlaying = false;
  Duration musicPosition = Duration.zero;
  Duration musicDuration = Duration.zero;
  String currentLyricsLrc = '';
  String currentLyricsTrans = '';
  String currentLyricsSource = '';
  bool searchingMusic = false;
  DateTime? _musicInterruptedAt;
  bool _musicWasPlayingBeforeVideo = false;
  DateTime? _lastCloudReportAt;

  // Global Search + Cursor Paging + Source Scope + Hot Search
  String searchQuery = '';
  String searchPluginId = '';
  int searchPage = 1;
  String? searchNextCursor;
  bool searchHasMore = false;
  bool loadingMoreSearch = false;
  List<MediaItem> searchResults = [];
  List<MediaItem> searchSuggestions = [];
  List<MediaItem> hotSearchItems = [];
  bool searchingMedia = false;

  final List<StreamSubscription<dynamic>> _subs = [];
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) {
      super.notifyListeners();
    }
  }

  AppController() {
    videoPlayer = Player(
      configuration: const PlayerConfiguration(
        title: 'iDuanJu Video',
        bufferSize: 32 * 1024 * 1024,
      ),
    );
    videoController = VideoController(videoPlayer);
    musicPlayer = Player(
      configuration: const PlayerConfiguration(title: 'iDuanJu Music'),
    );

    _subs.add(musicPlayer.stream.playing.listen((p) {
      if (_disposed) return;
      musicPlaying = p;
      notifyListeners();
    }));
    _subs.add(musicPlayer.stream.position.listen((pos) {
      if (_disposed) return;
      musicPosition = pos;
      notifyListeners();
    }));
    _subs.add(musicPlayer.stream.duration.listen((dur) {
      if (_disposed) return;
      musicDuration = dur;
      notifyListeners();
    }));
    _subs.add(musicPlayer.stream.completed.listen((done) {
      if (_disposed) return;
      if (done && musicQueue.isNotEmpty) {
        playNextMusic();
      }
    }));
    _subs.add(videoPlayer.stream.playing.listen((playing) {
      if (_disposed) return;
      if (playing && musicPlaying) {
        _interruptMusicForVideo();
      }
      notifyListeners();
    }));
    _subs.add(videoPlayer.stream.completed.listen((done) {
      if (_disposed) return;
      if (done && activeDetail != null && activeLiveChannelTitle == null) {
        final eps = activeDetail!.lines.elementAtOrNull(activeLineIndex)?.episodes ?? const [];
        if (activeEpisodeIndex + 1 < eps.length) {
          playEpisode(activeLineIndex, activeEpisodeIndex + 1);
        }
      }
    }));
    _subs.add(videoPlayer.stream.position.listen((pos) {
      if (_disposed) return;
      if (activeDetail != null && pos.inSeconds > 0 && pos.inSeconds % 10 == 0) {
        _saveCurrentProgress(pos);
      }
    }));

    if (Platform.isMacOS) {
      _floatingChannel.setMethodCallHandler(_handleFloatingMethodCall);
    }
  }

  Future<dynamic> _handleFloatingMethodCall(MethodCall call) async {
    if (_disposed) return null;
    final args = (call.arguments is Map) ? Map<String, dynamic>.from(call.arguments as Map) : const <String, dynamic>{};
    switch (call.method) {
      case 'onSelectEpisode':
        final idx = (args['index'] as num?)?.toInt();
        if (idx != null) {
          await playEpisode(activeLineIndex, idx);
        }
        return true;
      case 'onToggleFavorite':
        if (activeDetail != null) {
          await toggleFavorite(activeDetail!);
        }
        return true;
      case 'onProgress':
        final posMs = (args['positionMs'] as num?)?.toInt() ?? 0;
        final durMs = (args['durationMs'] as num?)?.toInt() ?? 0;
        if (posMs > 0) {
          await _saveCurrentProgress(Duration(milliseconds: posMs), overrideDurationMs: durMs);
        }
        return true;
      case 'onRestoreToMain':
        final posMs = (args['positionMs'] as num?)?.toInt() ?? 0;
        final playing = (args['playing'] as bool?) ?? true;
        final rate = (args['rate'] as num?)?.toDouble() ?? playbackSpeed;
        floatingVideoActive = false;
        playbackSpeed = rate;
        musicNowPlayingOpen = false;
        inspectingDetail = null;
        inspectingActor = null;
        activeTab = NavTab.player;
        notifyListeners();
        if (_activeStreamUrl != null && _activeStreamUrl!.isNotEmpty) {
          _interruptMusicForVideo();
          await videoPlayer.open(
            Media(_activeStreamUrl!, httpHeaders: _activeStreamHeaders),
            play: playing,
          );
          await videoPlayer.setRate(rate);
          if (posMs > 800) {
            await Future<void>.delayed(const Duration(milliseconds: 220));
            await videoPlayer.seek(Duration(milliseconds: posMs));
          }
        }
        return true;
      case 'onClosed':
        final posMs = (args['positionMs'] as num?)?.toInt() ?? 0;
        floatingVideoActive = false;
        if (posMs > 0) {
          await _saveCurrentProgress(Duration(milliseconds: posMs));
        }
        _maybeResumeMusicAfterVideo();
        notifyListeners();
        return true;
      case 'onPlaybackError':
        final err = args['error']?.toString() ?? '未知错误';
        floatingVideoActive = false;
        notifyListeners();
        showToast('独立悬浮窗暂不支持该流格式（$err），已切换为小窗模式');
        activeTab = NavTab.player;
        notifyListeners();
        if (_activeStreamUrl != null && _activeStreamUrl!.isNotEmpty) {
          await videoPlayer.open(Media(_activeStreamUrl!, httpHeaders: _activeStreamHeaders));
          await videoPlayer.setRate(playbackSpeed);
        }
        await toggleMiniDramaWindow();
        return true;
    }
    return null;
  }

  Future<void> bootstrap() async {
    try {
      final supportDir = await getApplicationSupportDirectory();
      final dataDir = '${supportDir.path}${Platform.pathSeparator}iduanju_core';
      core = await IdjCoreBridge.initialize(dataDir);
      await refreshSnapshot();
      await refreshLogs();
      initialized = true;
      notifyListeners();
      final first = videoSources.firstOrNull;
      if (first != null) {
        await selectHomeSource(first.$1);
      }
    } catch (e) {
      bootError = e.toString();
      initialized = true;
      notifyListeners();
    }
  }

  // ==================== Computed Source Lists ====================

  /// Non-adult plugins always sort before adult plugins (preserving install order per tier).
  List<InstalledPlugin> get visiblePlugins {
    final list = plugins.where((p) => !p.adult || settings.showAdult).toList();
    final nonAdult = list.where((p) => !p.adult).toList();
    final adult = list.where((p) => p.adult).toList();
    return [...nonAdult, ...adult];
  }

  /// Prioritizes plugins that expose `isRank` categories (non-adult first, Apple CategoryView parity).
  List<InstalledPlugin> get rankCapablePlugins {
    final list = List<InstalledPlugin>.from(videoOnlyPlugins);
    int score(InstalledPlugin p) {
      int s = 0;
      if (p.cachedCategories.any((c) => c.isRank)) s += 8;
      if (!p.adult) s += 4;
      if (p.hasCap('peopleRank')) s += 2;
      if (p.type == 'shortdrama') s += 1;
      return s;
    }
    list.sort((a, b) => score(b).compareTo(score(a)));
    return list;
  }

  List<(String, String, String)> get videoSources {
    final out = <(String, String, String)>[];
    for (final p in visiblePlugins) {
      if (!p.enabled) continue;
      if (p.type == 'video' || p.type == 'shortdrama' || p.type == 'comic') {
        out.add((p.id, p.name, p.type));
      }
    }
    if (settings.enableMaccms || settings.enableTvbox) {
      for (final s in maccmsSites) {
        if (s.enabled && (!s.adult || settings.showAdult)) {
          out.add((s.key, s.name, 'video'));
        }
      }
    }
    return out;
  }

  List<InstalledPlugin> get videoOnlyPlugins => visiblePlugins
      .where((p) => p.enabled && (p.type == 'video' || p.type == 'shortdrama'))
      .toList();

  List<InstalledPlugin> get filterCapablePlugins =>
      videoOnlyPlugins.where((p) => p.hasCap('filterPanel')).toList();

  List<InstalledPlugin> get peopleRankPlugins =>
      visiblePlugins.where((p) => p.enabled && p.hasCap('peopleRank')).toList();

  /// Main Profile account list excludes `music` plugins (which manage login inside Music Hub).
  List<InstalledPlugin> get loginCapablePlugins =>
      visiblePlugins.where((p) => p.enabled && p.allowsLogin && p.type != 'music').toList();

  List<InstalledPlugin> get comicPlugins =>
      visiblePlugins.where((p) => p.enabled && p.type == 'comic').toList();

  /// Unified music sources: ALL `type: "music"` idj1 plugins + MusicFree + LX + NAS!
  List<UnifiedMusicSource> get unifiedMusicSources {
    final out = <UnifiedMusicSource>[];
    for (final p in plugins) {
      if (p.type != 'music') continue;
      out.add(UnifiedMusicSource(
        id: p.id,
        name: p.name,
        protocol: 'idj1',
        version: p.version,
        author: p.author,
        enabled: p.enabled,
        capabilities: p.capabilities,
        allowsLogin: p.allowsLogin,
        supportsQrLogin: p.supportsQrLogin,
        profile: accountProfiles[p.id],
      ));
    }
    for (final m in musicPlugins) {
      out.add(UnifiedMusicSource(
        id: m.id,
        name: m.name,
        protocol: m.protocol,
        version: m.version,
        author: m.author,
        enabled: m.enabled,
        capabilities: m.capabilities,
      ));
    }
    return out;
  }

  List<String> get homeGroups {
    final groups = <String>[];
    for (final c in homeCategories) {
      final g = c.resolvedGroup;
      if (g != null && !groups.contains(g)) {
        groups.add(g);
      }
    }
    return groups;
  }

  List<CategoryDef> get visibleHomeSubCategories {
    final groups = homeGroups;
    if (groups.isEmpty) return homeCategories;
    final g = (activeHomeGroup != null && groups.contains(activeHomeGroup))
        ? activeHomeGroup!
        : groups.first;
    return homeCategories.where((c) => c.resolvedGroup == g).toList();
  }

  void invalidateDiscoverCaches() {
    _actorRankGen++;
    discoverPluginId = null;
    discoverCategories = [];
    discoverRankGroup = null;
    discoverRankCatId = null;
    discoverRankItems = [];
    discoverRankOffset = 0;
    discoverRankSessionId = null;
    filterPluginId = null;
    filterRows = [];
    filterItems = [];
    filterOffset = 0;
    filterSessionId = null;
    actorRankPluginId = null;
    rankedActors = [];
    actorRankOffset = 0;
    actorRankSessionId = '';
    actorRankHasMore = true;
    loadingActorRank = false;
    hotSearchItems = [];
    musicHubLoaded = false;
  }

  // ==================== Shell & UI State ====================

  bool get hasActiveVideo => activeDetail != null || activeLiveChannelTitle != null;

  void showToast(String msg) {
    toastMessage = msg;
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(seconds: 3), () {
      toastMessage = null;
      notifyListeners();
    });
    notifyListeners();
  }

  void setMusicNowPlayingOpen(bool open) {
    if (musicNowPlayingOpen == open) return;
    musicNowPlayingOpen = open;
    notifyListeners();
  }

  void setMusicSubTab(int idx) {
    if (musicSubTab == idx) return;
    musicSubTab = idx;
    notifyListeners();
  }

  void closeOverlays() {
    if (musicNowPlayingOpen) {
      musicNowPlayingOpen = false;
      notifyListeners();
      return;
    }
    if (inspectingActor != null || loadingActor) {
      inspectingActor = null;
      loadingActor = false;
      actorError = null;
      notifyListeners();
      return;
    }
    if (inspectingDetail != null || loadingDetail) {
      inspectingDetail = null;
      loadingDetail = false;
      detailError = null;
      notifyListeners();
    }
  }

  void setTab(NavTab tab) {
    if (tab == NavTab.player && !hasActiveVideo) {
      showToast('请先选择一部剧集或直播开始播放');
      return;
    }
    if (tab == NavTab.player && floatingVideoActive) {
      restoreFloatingVideoToMain();
      return;
    }
    final leavingPlayer = activeTab == NavTab.player && tab != NavTab.player;
    if (tab != NavTab.player) {
      _returnTab = tab;
    } else {
      musicNowPlayingOpen = false;
    }
    inspectingDetail = null;
    inspectingActor = null;
    loadingDetail = false;
    loadingActor = false;
    activeTab = tab;
    if (leavingPlayer && !floatingVideoActive) {
      videoPlayer.pause();
      _maybeResumeMusicAfterVideo();
    }
    if (tab == NavTab.discover) {
      ensureDiscoverLoaded();
    } else if (tab == NavTab.music) {
      ensureMusicHubLoaded();
    } else if (tab == NavTab.plugins) {
      refreshLogs();
    }
    notifyListeners();
  }

  Future<void> closePlayer() async {
    if (miniDramaWindowMode) {
      await toggleMiniDramaWindow();
    }
    setTab(_returnTab == NavTab.player ? NavTab.home : _returnTab);
  }

  void toggleRailExpanded() {
    railExpanded = !railExpanded;
    notifyListeners();
  }

  void setCommandPalette(bool open) {
    commandPaletteOpen = open;
    if (!open) searchSuggestions = [];
    notifyListeners();
  }

  Future<void> toggleTheme() async {
    await updateSettings(settings.copyWith(darkMode: !settings.darkMode));
  }

  Future<void> updateSettings(AppSettings next) async {
    final adultChanged = next.showAdult != settings.showAdult;
    settings = next;
    notifyListeners();
    if (core == null) return;
    try {
      await core!.invoke('settings.update', next.toJson());
      if (adultChanged) {
        if (!next.showAdult &&
            activeSourceId != null &&
            !videoSources.any((s) => s.$1 == activeSourceId)) {
          final first = videoSources.firstOrNull;
          if (first != null) await selectHomeSource(first.$1);
        } else if (next.showAdult && activeSourceId == null && videoSources.isNotEmpty) {
          await selectHomeSource(videoSources.first.$1);
        }
      }
    } catch (e) {
      showToast('保存设置失败：$e');
    }
  }

  Future<void> refreshSnapshot() async {
    if (core == null) return;
    final data = await core!.invoke('library.snapshot') as Map<String, dynamic>;
    plugins = ((data['plugins'] as List?) ?? const [])
        .map((e) => InstalledPlugin.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    subscriptions = ((data['subscriptions'] as List?) ?? const [])
        .map((e) => PluginSubscription.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    musicPlugins = ((data['musicPlugins'] as List?) ?? const [])
        .map((e) => MusicPluginConfig.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    maccmsSites = ((data['maccmsSites'] as List?) ?? const [])
        .map((e) => MacCmsSite.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    liveSources = ((data['liveSources'] as List?) ?? const [])
        .map((e) => LivePlaylistSource.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    history = ((data['history'] as List?) ?? const [])
        .map((e) => WatchProgress.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    favorites = ((data['favorites'] as List?) ?? const [])
        .map((e) => FavoriteMedia.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    musicFavorites = ((data['musicFavorites'] as List?) ?? const [])
        .map((e) => MusicTrack.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    final rawProfs = data['accountProfiles'];
    if (rawProfs is Map) {
      accountProfiles = rawProfs.map((k, v) => MapEntry(
            k.toString(),
            PluginAccountProfile.fromJson(Map<String, dynamic>.from(v as Map)),
          ));
    } else {
      accountProfiles = {};
    }
    if (data['settings'] is Map) {
      settings = AppSettings.fromJson(Map<String, dynamic>.from(data['settings'] as Map));
    }
    notifyListeners();
  }

  Future<void> refreshLogs({String scope = ''}) async {
    if (core == null) return;
    final list = await core!.invoke('logs.list', {'scope': scope}) as List;
    logs = list
        .map((e) => CoreLogEntry.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList()
        .reversed
        .toList();
    notifyListeners();
  }

  // ==================== Home Feed ====================

  Future<void> selectHomeSource(String sourceId) async {
    if (core == null) return;
    activeSourceId = sourceId;
    activeHomeGroup = null;
    activeCategoryId = null;
    homePage = 1;
    homeHasMore = false;
    loadingHome = true;
    homeError = null;
    notifyListeners();
    try {
      final res = await core!.invoke('plugin.home', {'pluginId': sourceId}) as Map<String, dynamic>;
      homeCategories = ((res['categories'] as List?) ?? const [])
          .map((e) => CategoryDef.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      homeItems = ((res['items'] as List?) ?? const [])
          .map((e) => MediaItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final groups = homeGroups;
      if (groups.isNotEmpty) {
        activeHomeGroup = groups.first;
      }
      if (homeCategories.isNotEmpty) {
        activeCategoryId = visibleHomeSubCategories.firstOrNull?.id ?? homeCategories.first.id;
        homeHasMore = true;
      }
      if (homeItems.isEmpty && activeCategoryId != null) {
        await selectHomeCategory(activeCategoryId!);
      }
    } catch (e) {
      homeError = e.toString();
      homeItems = [];
    } finally {
      loadingHome = false;
      notifyListeners();
    }
  }

  Future<void> selectHomeGroup(String group) async {
    activeHomeGroup = group;
    final firstSub = visibleHomeSubCategories.firstOrNull;
    notifyListeners();
    if (firstSub != null) {
      await selectHomeCategory(firstSub.id);
    }
  }

  Future<void> selectHomeCategory(String categoryId) async {
    if (core == null || activeSourceId == null) return;
    activeCategoryId = categoryId;
    homePage = 1;
    homeOffset = 0;
    homeSessionId = null;
    homeHasMore = false;
    loadingHome = true;
    homeError = null;
    notifyListeners();
    try {
      final res = await core!.invoke('plugin.category', {
        'pluginId': activeSourceId,
        'categoryId': categoryId,
        'page': 1,
        'offset': 0,
      }) as Map<String, dynamic>;
      homeItems = ((res['items'] as List?) ?? const [])
          .map((e) => MediaItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      homeOffset = (res['nextOffset'] as num?)?.toInt() ?? homeItems.length;
      homeSessionId = res['sessionId']?.toString();
      homeHasMore = res['hasMore'] == true;
    } catch (e) {
      homeError = e.toString();
    } finally {
      loadingHome = false;
      notifyListeners();
    }
  }

  Future<void> loadMoreHome() async {
    if (core == null || activeSourceId == null || activeCategoryId == null) return;
    if (loadingMoreHome || !homeHasMore) return;
    loadingMoreHome = true;
    notifyListeners();
    try {
      final nextPage = homePage + 1;
      final res = await core!.invoke('plugin.category', {
        'pluginId': activeSourceId,
        'categoryId': activeCategoryId,
        'page': nextPage,
        'offset': homeOffset,
        if (homeSessionId != null && homeSessionId!.isNotEmpty) 'sessionId': homeSessionId,
        'seenIds': homeItems.map((e) => e.id).take(200).toList(),
      }) as Map<String, dynamic>;
      final added = ((res['items'] as List?) ?? const [])
          .map((e) => MediaItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final seen = homeItems.map((e) => e.id).toSet();
      final fresh = added.where((e) => !seen.contains(e.id)).toList();
      homeItems = [...homeItems, ...fresh];
      homePage = nextPage;
      homeOffset = (res['nextOffset'] as num?)?.toInt() ?? (homeOffset + added.length);
      final ns = res['sessionId']?.toString();
      if (ns != null && ns.isNotEmpty) homeSessionId = ns;
      homeHasMore = res['hasMore'] == true && fresh.isNotEmpty;
    } catch (e) {
      showToast('加载更多失败：$e');
    } finally {
      loadingMoreHome = false;
      notifyListeners();
    }
  }

  // ==================== Discover (`找剧`: 榜单 / 筛选 / 剧星榜) ====================

  void setDiscoverMode(int mode) {
    discoverMode = mode;
    notifyListeners();
    ensureDiscoverLoaded();
  }

  Future<void> ensureDiscoverLoaded() async {
    if (core == null) return;
    if (discoverMode == 0) {
      final pid = discoverPluginId ?? rankCapablePlugins.firstOrNull?.id;
      if (pid != null && (discoverRankItems.isEmpty || discoverPluginId != pid)) {
        await selectDiscoverRankPlugin(pid);
      }
    } else if (discoverMode == 1) {
      final pid = filterPluginId ?? filterCapablePlugins.firstOrNull?.id;
      if (pid != null && (filterRows.isEmpty || filterPluginId != pid)) {
        await selectFilterPlugin(pid);
      }
    } else if (discoverMode == 2) {
      final pid = actorRankPluginId ?? peopleRankPlugins.firstOrNull?.id;
      if (pid != null && (rankedActors.isEmpty || actorRankPluginId != pid)) {
        await selectActorRankPlugin(pid);
      }
    }
  }

  List<String> get discoverRankGroups {
    final groups = <String>[];
    for (final c in discoverCategories) {
      final g = c.resolvedGroup;
      if (g != null && !groups.contains(g)) {
        groups.add(g);
      }
    }
    return groups;
  }

  List<CategoryDef> get discoverVisibleRankSubs {
    final groups = discoverRankGroups;
    if (groups.isEmpty) return discoverCategories;
    final g = (discoverRankGroup != null && groups.contains(discoverRankGroup))
        ? discoverRankGroup!
        : groups.first;
    return discoverCategories.where((c) => c.resolvedGroup == g).toList();
  }

  Future<void> selectDiscoverRankPlugin(String pid) async {
    if (core == null) return;
    discoverPluginId = pid;
    discoverRankGroup = null;
    discoverRankCatId = null;
    loadingDiscoverRank = true;
    notifyListeners();
    try {
      final pl = plugins.where((p) => p.id == pid).firstOrNull;
      var cats = pl?.cachedCategories ?? const <CategoryDef>[];
      if (cats.isEmpty) {
        final h = await core!.invoke('plugin.home', {'pluginId': pid}) as Map<String, dynamic>;
        cats = ((h['categories'] as List?) ?? const [])
            .map((e) => CategoryDef.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
      final ranked = cats.where((c) => c.isRank).toList();
      discoverCategories = ranked.isNotEmpty ? ranked : cats;
      final groups = discoverRankGroups;
      if (groups.isNotEmpty) discoverRankGroup = groups.first;
      final firstSub = discoverVisibleRankSubs.firstOrNull;
      if (firstSub != null) {
        await selectDiscoverRankCategory(firstSub.id);
      }
    } catch (e) {
      showToast('加载榜单失败：$e');
    } finally {
      loadingDiscoverRank = false;
      notifyListeners();
    }
  }

  Future<void> selectDiscoverRankGroup(String group) async {
    discoverRankGroup = group;
    final first = discoverVisibleRankSubs.firstOrNull;
    notifyListeners();
    if (first != null) await selectDiscoverRankCategory(first.id);
  }

  Future<void> selectDiscoverRankCategory(String catId, {bool loadMore = false}) async {
    if (core == null || discoverPluginId == null) return;
    if (loadMore && (!discoverRankHasMore || loadingDiscoverRank)) return;
    if (!loadMore) {
      discoverRankCatId = catId;
      discoverRankPage = 1;
      discoverRankOffset = 0;
      discoverRankSessionId = null;
      discoverRankItems = [];
    }
    loadingDiscoverRank = true;
    notifyListeners();
    try {
      final page = loadMore ? discoverRankPage + 1 : 1;
      final res = await core!.invoke('plugin.category', {
        'pluginId': discoverPluginId,
        'categoryId': catId,
        'page': page,
        'offset': loadMore ? discoverRankOffset : 0,
        if (loadMore && discoverRankSessionId != null && discoverRankSessionId!.isNotEmpty)
          'sessionId': discoverRankSessionId,
        if (loadMore) 'seenIds': discoverRankItems.map((e) => e.id).take(200).toList(),
      }) as Map<String, dynamic>;
      final fetched = ((res['items'] as List?) ?? const [])
          .map((e) => MediaItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      if (loadMore) {
        final seen = discoverRankItems.map((e) => e.id).toSet();
        final fresh = fetched.where((e) => !seen.contains(e.id)).toList();
        discoverRankItems = [...discoverRankItems, ...fresh];
        discoverRankHasMore = res['hasMore'] == true && fresh.isNotEmpty;
      } else {
        discoverRankItems = fetched;
        discoverRankHasMore = res['hasMore'] == true && fetched.isNotEmpty;
      }
      discoverRankPage = page;
      discoverRankOffset = (res['nextOffset'] as num?)?.toInt() ?? (discoverRankOffset + fetched.length);
      final ns = res['sessionId']?.toString();
      if (ns != null && ns.isNotEmpty) discoverRankSessionId = ns;
    } catch (e) {
      showToast('加载榜单失败：$e');
    } finally {
      loadingDiscoverRank = false;
      notifyListeners();
    }
  }

  Future<void> selectFilterPlugin(String pid) async {
    if (core == null) return;
    filterPluginId = pid;
    selectedFilters = {};
    filterRows = [];
    filterItems = [];
    loadingFilter = true;
    notifyListeners();
    await _loadFilterPanelAndQuery(genre: '');
  }

  Future<void> selectFilterOption(String rowType, String optionId) async {
    if (optionId.isEmpty) {
      selectedFilters.remove(rowType);
    } else {
      selectedFilters[rowType] = optionId;
    }
    if (rowType == 'genre') {
      // Genre row reloads dependent rows from plugin
      final kept = selectedFilters['genre'] ?? '';
      selectedFilters = kept.isEmpty ? {} : {'genre': kept};
      await _loadFilterPanelAndQuery(genre: kept);
    } else {
      await queryFilteredItems(loadMore: false);
    }
  }

  Future<void> resetAllFilters() async {
    selectedFilters = {};
    await _loadFilterPanelAndQuery(genre: '');
  }

  Future<void> _loadFilterPanelAndQuery({required String genre}) async {
    if (core == null || filterPluginId == null) return;
    loadingFilter = true;
    notifyListeners();
    try {
      final res = await core!.invoke('plugin.filter_panel', {
        'pluginId': filterPluginId,
        'genre': genre,
      }) as Map<String, dynamic>;
      filterRows = ((res['rows'] as List?) ?? const [])
          .map((e) => FilterRow.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      showToast('加载筛选条件失败：$e');
    }
    await queryFilteredItems(loadMore: false);
  }

  Future<void> queryFilteredItems({required bool loadMore}) async {
    if (core == null || filterPluginId == null) return;
    if (loadMore && (!filterHasMore || loadingFilter)) return;
    if (!loadMore) {
      filterOffset = 0;
      filterSessionId = null;
      filterItems = [];
    }
    loadingFilter = true;
    notifyListeners();
    try {
      final filterIds = selectedFilters.values.where((v) => v.isNotEmpty).toList();
      final res = await core!.invoke('plugin.category', {
        'pluginId': filterPluginId,
        'categoryId': '__filter',
        'page': (filterOffset ~/ 12) + 1,
        'filters': filterIds,
        'offset': filterOffset,
        'sessionId': filterSessionId ?? '',
        'seenIds': filterItems.map((e) => e.id).take(200).toList(),
      }) as Map<String, dynamic>;
      final fetched = ((res['items'] as List?) ?? const [])
          .map((e) => MediaItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      if (loadMore) {
        final seen = filterItems.map((e) => e.id).toSet();
        filterItems = [...filterItems, ...fetched.where((e) => !seen.contains(e.id))];
      } else {
        filterItems = fetched;
      }
      filterOffset = (res['nextOffset'] as num?)?.toInt() ?? (filterOffset + fetched.length);
      filterSessionId = res['sessionId']?.toString();
      filterHasMore = res['hasMore'] == true && fetched.isNotEmpty;
    } catch (e) {
      showToast('筛选加载失败：$e');
    } finally {
      loadingFilter = false;
      notifyListeners();
    }
  }

  Future<void> selectActorRankPlugin(String pid) async {
    _actorRankGen++;
    actorRankPluginId = pid;
    rankedActors = [];
    actorRankOffset = 0;
    actorRankSessionId = '';
    actorRankHasMore = true;
    loadingActorRank = false;
    await loadMoreActorRank();
  }

  void setActorGenderFilter(String gender) {
    actorGenderFilter = gender;
    notifyListeners();
  }

  List<RankedActorItem> get filteredRankedActors => actorGenderFilter == 'all'
      ? rankedActors
      : rankedActors.where((a) => a.gender == actorGenderFilter).toList();

  Future<void> loadMoreActorRank() async {
    if (core == null || actorRankPluginId == null) return;
    if (loadingActorRank || !actorRankHasMore) return;
    final gen = _actorRankGen;
    final pid = actorRankPluginId!;
    loadingActorRank = true;
    notifyListeners();
    try {
      final res = await core!.invoke('plugin.people_rank', {
        'pluginId': pid,
        'offset': actorRankOffset,
        'sessionId': actorRankSessionId,
        'limit': 20,
        'startRank': rankedActors.length,
      }) as Map<String, dynamic>;
      if (gen != _actorRankGen || pid != actorRankPluginId) return;
      final fetched = ((res['actors'] as List?) ?? const [])
          .map((e) => RankedActorItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final seen = rankedActors.map((a) => a.id).toSet();
      rankedActors = [...rankedActors, ...fetched.where((a) => !seen.contains(a.id))];
      final rd = (res['rankDate'] ?? '').toString();
      if (rd.isNotEmpty) actorRankDate = rd;
      actorRankOffset = (res['nextOffset'] as num?)?.toInt() ?? (actorRankOffset + fetched.length);
      actorRankSessionId = (res['sessionId'] ?? actorRankSessionId).toString();
      actorRankHasMore = res['hasMore'] == true && fetched.isNotEmpty && rankedActors.length < 200;
    } catch (e) {
      if (gen == _actorRankGen) {
        showToast('加载剧星榜失败：$e');
      }
    } finally {
      if (gen == _actorRankGen) {
        loadingActorRank = false;
        notifyListeners();
      }
    }
  }

  // ==================== 42:58 Detail & Actor Profile ====================

  Future<void> openDetail(MediaItem item) async {
    if (core == null) return;
    final isComic = item.kind == 'comic' ||
        plugins.any((p) => p.id == item.pluginId && p.type == 'comic');
    if (isComic) {
      await openComic(item);
      return;
    }
    inspectingActor = null;
    loadingDetail = true;
    detailError = null;
    inspectingDetail = MediaDetail(
      id: item.id,
      pluginId: item.pluginId,
      title: item.title,
      cover: item.cover,
      desc: '',
      tags: item.tags,
      actors: item.actors,
      lines: const [],
      chapters: const [],
    );
    notifyListeners();
    try {
      final detailJson = await core!.invoke('plugin.detail', {
        'pluginId': item.pluginId,
        'id': item.id,
      }) as Map<String, dynamic>;
      inspectingDetail = MediaDetail.fromJson(detailJson);
    } catch (e) {
      detailError = e.toString();
    } finally {
      loadingDetail = false;
      notifyListeners();
    }
  }

  bool pluginSupportsPerson(String pluginId) =>
      visiblePlugins.any((p) => p.enabled && p.id == pluginId && p.hasCap('person'));

  Future<void> openActorProfile(String pluginId, String actorId, {String fallbackName = ''}) async {
    if (core == null) return;
    // Validate target plugin supports `person`; fallback to another person-capable plugin or global search!
    String resolvedPid = pluginId;
    if (actorId.isEmpty || !pluginSupportsPerson(resolvedPid)) {
      if (actorId.isNotEmpty) {
        final alt = visiblePlugins.where((p) => p.enabled && p.hasCap('person')).firstOrNull;
        if (alt != null && resolvedPid.isEmpty) {
          resolvedPid = alt.id;
        }
      }
    }
    if (actorId.isEmpty || !pluginSupportsPerson(resolvedPid)) {
      if (fallbackName.trim().isNotEmpty) {
        openSearch(fallbackName, pluginId: pluginId);
      }
      return;
    }
    loadingActor = true;
    actorError = null;
    inspectingActor = ActorProfileResult(
      actor: CelebrityItem(id: actorId, name: fallbackName, pluginId: resolvedPid),
    );
    notifyListeners();
    try {
      final res = await core!.invoke('plugin.person', {
        'pluginId': resolvedPid,
        'id': actorId,
      }) as Map<String, dynamic>;
      inspectingActor = ActorProfileResult.fromJson(res);
    } catch (e) {
      actorError = e.toString();
    } finally {
      loadingActor = false;
      notifyListeners();
    }
  }

  Future<void> playFromDetail(MediaDetail detail, {int lineIndex = 0, int? episodeIndex}) async {
    if (floatingVideoActive) {
      await closeFloatingVideo();
    }
    if (activeTab != NavTab.player) _returnTab = activeTab;
    musicNowPlayingOpen = false;
    final isShort = plugins.any((p) => p.id == detail.pluginId && p.type == 'shortdrama');
    verticalDramaMode = isShort;
    activeLiveChannelTitle = null;
    activeDetail = detail;
    inspectingDetail = null;
    inspectingActor = null;
    activeTab = NavTab.player;
    final prev = history.where((h) => h.sid == detail.sid).firstOrNull;
    final targetEp = episodeIndex ?? prev?.epIndex ?? 0;
    final eps = detail.lines.elementAtOrNull(lineIndex)?.episodes ?? const [];
    final safeEp = (targetEp >= 0 && targetEp < eps.length) ? targetEp : 0;
    notifyListeners();
    if (eps.isNotEmpty) {
      await playEpisode(lineIndex, safeEp);
    } else {
      playerError = '未找到可播放分集';
      notifyListeners();
    }
  }

  Future<void> openMedia(MediaItem item) async {
    if (core == null) return;
    final isComic = item.kind == 'comic' ||
        plugins.any((p) => p.id == item.pluginId && p.type == 'comic');
    if (isComic) {
      await openComic(item);
      return;
    }
    if (floatingVideoActive) {
      await closeFloatingVideo();
    }
    if (activeTab != NavTab.player) _returnTab = activeTab;
    musicNowPlayingOpen = false;
    final isShort = item.kind == 'shortdrama' ||
        plugins.any((p) => p.id == item.pluginId && p.type == 'shortdrama');
    verticalDramaMode = isShort;
    activeLiveChannelTitle = null;
    inspectingDetail = null;
    inspectingActor = null;
    activeTab = NavTab.player;
    loadingPlayer = true;
    playerError = null;
    notifyListeners();
    try {
      final detailJson = await core!.invoke('plugin.detail', {
        'pluginId': item.pluginId,
        'id': item.id,
      }) as Map<String, dynamic>;
      activeDetail = MediaDetail.fromJson(detailJson);
      activeLineIndex = 0;
      final prev = history.where((h) => h.sid == activeDetail!.sid).firstOrNull;
      activeEpisodeIndex = prev?.epIndex ?? 0;
      if (activeDetail!.lines.isNotEmpty && activeDetail!.lines.first.episodes.isNotEmpty) {
        final eps = activeDetail!.lines.first.episodes;
        if (activeEpisodeIndex >= eps.length) activeEpisodeIndex = 0;
        await playEpisode(0, activeEpisodeIndex);
      } else {
        playerError = '未找到可播放分集';
      }
    } catch (e) {
      playerError = e.toString();
    } finally {
      loadingPlayer = false;
      notifyListeners();
    }
  }

  Future<void> playEpisode(int lineIdx, int epIdx) async {
    if (core == null || activeDetail == null) return;
    if (lineIdx >= activeDetail!.lines.length) return;
    final line = activeDetail!.lines[lineIdx];
    if (epIdx < 0 || epIdx >= line.episodes.length) return;

    activeLineIndex = lineIdx;
    activeEpisodeIndex = epIdx;
    loadingPlayer = true;
    playerError = null;
    notifyListeners();

    final ep = line.episodes[epIdx];
    try {
      final resJson = await core!.invoke('plugin.play', {
        'pluginId': activeDetail!.pluginId,
        'id': activeDetail!.id,
        'episodeId': ep.id,
        'line': line.name,
      }) as Map<String, dynamic>;
      activePlayResult = PlayResult.fromJson(resJson);
      activeStreamIndex = 0;
      if (activePlayResult!.streams.isEmpty) {
        playerError = '插件未返回有效播放流';
      } else {
        final stream = activePlayResult!.streams.first;
        _activeStreamUrl = stream.playableUrl;
        _activeStreamHeaders = stream.headers;
        _interruptMusicForVideo();
        if (floatingVideoActive && Platform.isMacOS) {
          await _floatingChannel.invokeMethod('loadEpisode', {
            'url': stream.playableUrl,
            'headers': stream.headers,
            'title': activeDetail!.title,
            'episodeTitle': ep.name,
            'episodeIndex': epIdx,
            'episodeCount': line.episodes.length,
            'episodeNames': line.episodes.map((e) => e.name).toList(),
            'isFavorited': isFavorited(activeDetail!.sid),
            'positionMs': 0,
            'rate': playbackSpeed,
            'isVertical': verticalDramaMode,
          });
        } else {
          await videoPlayer.open(Media(stream.playableUrl, httpHeaders: stream.headers));
          await videoPlayer.setRate(playbackSpeed);
        }
        await _saveCurrentProgress(Duration.zero);
      }
    } catch (e) {
      playerError = e.toString();
    } finally {
      loadingPlayer = false;
      notifyListeners();
    }
  }

  Future<void> selectStream(int index) async {
    final streams = activePlayResult?.streams ?? const [];
    if (index < 0 || index >= streams.length) return;
    activeStreamIndex = index;
    final s = streams[index];
    _activeStreamUrl = s.playableUrl;
    _activeStreamHeaders = s.headers;
    await videoPlayer.open(Media(s.playableUrl, httpHeaders: s.headers));
    await videoPlayer.setRate(playbackSpeed);
    notifyListeners();
  }

  Future<void> playLocalFile(String path) async {
    if (floatingVideoActive) {
      await closeFloatingVideo();
    }
    if (activeTab != NavTab.player) _returnTab = activeTab;
    musicNowPlayingOpen = false;
    activeDetail = MediaDetail(
      id: path,
      pluginId: 'local',
      title: path.split(Platform.pathSeparator).last,
      cover: '',
      desc: path,
      tags: const ['本地文件'],
      actors: const [],
      lines: [
        PlayLine(name: '本地播放', episodes: [EpisodeItem(id: path, name: '本地媒体')]),
      ],
      chapters: const [],
    );
    activeLiveChannelTitle = null;
    inspectingDetail = null;
    activeTab = NavTab.player;
    _activeStreamUrl = Uri.file(path).toString();
    _activeStreamHeaders = const {};
    _interruptMusicForVideo();
    await videoPlayer.open(Media(path));
    await videoPlayer.setRate(playbackSpeed);
    showToast('正在播放本地文件');
    notifyListeners();
  }

  Future<void> playLiveChannel(TvChannel ch) async {
    if (floatingVideoActive) {
      await closeFloatingVideo();
    }
    musicNowPlayingOpen = false;
    activeLiveChannelTitle = ch.name;
    _activeStreamUrl = ch.url;
    _activeStreamHeaders = const {};
    _interruptMusicForVideo();
    await videoPlayer.open(Media(ch.url));
    notifyListeners();
  }

  Future<void> setPlaybackSpeed(double speed) async {
    playbackSpeed = speed;
    await videoPlayer.setRate(speed);
    notifyListeners();
  }

  void toggleVerticalDramaMode(bool vertical) {
    verticalDramaMode = vertical;
    notifyListeners();
  }

  void togglePlayerDrawer() {
    playerDrawerOpen = !playerDrawerOpen;
    notifyListeners();
  }

  void setComicDualPage(bool dual) {
    comicDualPage = dual;
    notifyListeners();
  }

  Future<void> popOutFloatingVideo() async {
    if (!hasActiveVideo) {
      showToast('请先选择剧集开始播放后再弹出独立悬浮窗');
      return;
    }
    if (!Platform.isMacOS || _activeStreamUrl == null || _activeStreamUrl!.isEmpty) {
      await toggleMiniDramaWindow();
      return;
    }
    try {
      final posMs = videoPlayer.state.position.inMilliseconds;
      final vol = videoPlayer.state.volume;
      await videoPlayer.pause();
      if (miniDramaWindowMode) {
        await toggleMiniDramaWindow();
      }
      final detail = activeDetail;
      final eps = detail?.lines.elementAtOrNull(activeLineIndex)?.episodes ?? const [];
      await _floatingChannel.invokeMethod('open', {
        'url': _activeStreamUrl!,
        'headers': _activeStreamHeaders,
        'title': detail?.title ?? (activeLiveChannelTitle ?? '正在播放'),
        'episodeTitle': eps.elementAtOrNull(activeEpisodeIndex)?.name ?? '',
        'episodeIndex': activeEpisodeIndex,
        'episodeCount': eps.length,
        'episodeNames': eps.map((e) => e.name).toList(),
        'isFavorited': detail != null && isFavorited(detail.sid),
        'positionMs': posMs,
        'rate': playbackSpeed,
        'volume': vol,
        'isVertical': verticalDramaMode,
      });
      floatingVideoActive = true;
      // Return main window immediately to full-size browsing so user can search/browse while watching!
      activeTab = _returnTab == NavTab.player ? NavTab.home : _returnTab;
      notifyListeners();
      showToast('已弹出独立置顶悬浮窗 — 主窗可继续找剧，支持游戏超置顶');
    } catch (_) {
      await toggleMiniDramaWindow();
    }
  }

  Future<void> restoreFloatingVideoToMain() async {
    if (!floatingVideoActive) {
      if (hasActiveVideo) setTab(NavTab.player);
      return;
    }
    if (Platform.isMacOS) {
      try {
        await _floatingChannel.invokeMethod('restore');
        return;
      } catch (_) {}
    }
    floatingVideoActive = false;
    activeTab = NavTab.player;
    notifyListeners();
  }

  Future<void> closeFloatingVideo() async {
    if (!floatingVideoActive) return;
    floatingVideoActive = false;
    if (Platform.isMacOS) {
      try {
        await _floatingChannel.invokeMethod('close');
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> toggleMiniDramaWindow() async {
    if (!miniDramaWindowMode && !hasActiveVideo) {
      showToast('请先选择剧集开始播放后再开启小窗');
      return;
    }
    try {
      if (!miniDramaWindowMode) {
        _savedWindowBounds = await windowManager.getBounds();
        miniDramaWindowMode = true;
        verticalDramaMode = true;
        await windowManager.setAlwaysOnTop(true);
        await windowManager.setMinimumSize(const Size(320, 560));
        await windowManager.setSize(const Size(360, 640));
      } else {
        miniDramaWindowMode = false;
        await windowManager.setAlwaysOnTop(false);
        await windowManager.setMinimumSize(const Size(960, 640));
        if (_savedWindowBounds != null) {
          await windowManager.setBounds(_savedWindowBounds!);
        } else {
          await windowManager.setSize(const Size(1360, 860));
        }
      }
      notifyListeners();
    } catch (e) {
      showToast('窗口模式切换失败：$e');
    }
  }

  Future<void> toggleBossHide() async {
    await videoPlayer.pause();
    await musicPlayer.pause();
    await windowManager.minimize();
  }

  // ==================== Comic ====================

  Future<void> openComic(MediaItem item) async {
    if (core == null) return;
    inspectingDetail = null;
    activeTab = NavTab.comic;
    loadingComic = true;
    notifyListeners();
    try {
      final detailJson = await core!.invoke('plugin.detail', {
        'pluginId': item.pluginId,
        'id': item.id,
      }) as Map<String, dynamic>;
      activeComic = MediaDetail.fromJson(detailJson);
      activeComicChapterIndex = 0;
      if (activeComic!.chapters.isNotEmpty) {
        await loadComicChapter(0);
      }
    } catch (e) {
      showToast('打开漫画失败：$e');
    } finally {
      loadingComic = false;
      notifyListeners();
    }
  }

  Future<void> loadComicChapter(int idx) async {
    if (core == null || activeComic == null) return;
    if (idx < 0 || idx >= activeComic!.chapters.length) return;
    activeComicChapterIndex = idx;
    loadingComic = true;
    notifyListeners();
    try {
      final res = await core!.invoke('plugin.pages', {
        'pluginId': activeComic!.pluginId,
        'chapterId': activeComic!.chapters[idx].id,
      }) as Map<String, dynamic>;
      comicImages = ((res['images'] as List?) ?? const [])
          .map((e) => ComicImageItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      showToast('加载章节失败：$e');
    } finally {
      loadingComic = false;
      notifyListeners();
    }
  }

  // ==================== Unified Yimeng Music Hub ====================

  Future<void> ensureMusicHubLoaded({bool force = false}) async {
    if (core == null) return;
    if (loadingMusicHub) return;
    if (musicHubLoaded && !force) return;
    if (unifiedMusicSources.where((s) => s.enabled).isEmpty) return;

    loadingMusicHub = true;
    notifyListeners();
    try {
      final results = await Future.wait([
        core!.invoke('music.charts').catchError((_) => {'charts': []}),
        core!.invoke('music.playlists').catchError((_) => {'playlists': []}),
        core!.invoke('music.daily').catchError((_) => {'tracks': []}),
        core!.invoke('music.fm').catchError((_) => {'tracks': []}),
        core!.invoke('music.account_playlists').catchError((_) => {'playlists': []}),
      ]);
      final chartsMap = results[0] as Map<String, dynamic>;
      final plMap = results[1] as Map<String, dynamic>;
      final dailyMap = results[2] as Map<String, dynamic>;
      final fmMap = results[3] as Map<String, dynamic>;
      final cloudMap = results[4] as Map<String, dynamic>;

      musicCharts = ((chartsMap['charts'] as List?) ?? const [])
          .map((e) => MusicChart.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      musicPlaylists = ((plMap['playlists'] as List?) ?? const [])
          .map((e) => MusicPlaylist.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      musicDailyTracks = ((dailyMap['tracks'] as List?) ?? const [])
          .map((e) => MusicTrack.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      musicFmTracks = ((fmMap['tracks'] as List?) ?? const [])
          .map((e) => MusicTrack.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      musicFmLabel = (fmMap['sourceLabel'] ?? '私人 FM').toString();
      musicCloudPlaylists = ((cloudMap['playlists'] as List?) ?? const [])
          .map((e) => MusicPlaylist.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      musicHubLoaded = true;
    } catch (e) {
      showToast('加载音乐广场失败：$e');
    } finally {
      loadingMusicHub = false;
      notifyListeners();
    }
  }

  Future<List<MusicTrack>> fetchPlaylistTracks(MusicPlaylist pl) async {
    if (pl.tracks.isNotEmpty) return pl.tracks;
    if (core == null) return const [];
    try {
      final res = await core!.invoke('music.playlist_detail', {
        'pluginId': pl.pluginId,
        'id': pl.id,
      }) as Map<String, dynamic>;
      return ((res['tracks'] as List?) ?? const [])
          .map((e) => MusicTrack.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      showToast('读取歌单失败：$e');
      return const [];
    }
  }

  Future<void> searchMusic(String query, {String pluginId = ''}) async {
    if (core == null || query.trim().isEmpty) return;
    searchingMusic = true;
    notifyListeners();
    try {
      final res = await core!.invoke('music.search', {
        'query': query.trim(),
        if (pluginId.isNotEmpty) 'pluginId': pluginId,
      }) as Map<String, dynamic>;
      musicResults = ((res['tracks'] as List?) ?? const [])
          .map((e) => MusicTrack.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      showToast('搜歌失败：$e');
    } finally {
      searchingMusic = false;
      notifyListeners();
    }
  }

  Future<void> playMusicTrack(MusicTrack track, {List<MusicTrack>? queue}) async {
    if (core == null) return;
    if (queue != null && queue.isNotEmpty) {
      musicQueue = List<MusicTrack>.from(queue);
      musicQueueIndex = musicQueue.indexWhere((t) => t.uid == track.uid);
      if (musicQueueIndex < 0) {
        musicQueue.insert(0, track);
        musicQueueIndex = 0;
      }
    } else if (musicQueue.isEmpty) {
      musicQueue = [track];
      musicQueueIndex = 0;
    } else {
      final idx = musicQueue.indexWhere((t) => t.uid == track.uid);
      if (idx >= 0) {
        musicQueueIndex = idx;
      } else {
        musicQueue.insert(0, track);
        musicQueueIndex = 0;
      }
    }
    currentTrack = track;
    currentLyricsLrc = '';
    currentLyricsTrans = '';
    currentLyricsSource = '';
    currentAudioQuality = '';
    currentAudioSource = track.platform;
    notifyListeners();

    try {
      final res = await core!.invoke('music.resolve', {
        'pluginId': track.pluginId,
        'track': track.toJson(),
        'quality': 'high',
      }) as Map<String, dynamic>;
      final url = (res['proxiedUrl'] ?? res['url'] ?? '').toString();
      if (url.isEmpty) throw const RpcException('E_PLAY', '未能解析歌曲直链');
      currentAudioQuality = (res['quality'] ?? '').toString();
      currentAudioSource = (res['actualSource'] ?? track.platform).toString();
      await videoPlayer.pause();
      await musicPlayer.open(Media(url));
      notifyListeners();

      // Fetch synced lyrics from native plugin first, then LRCLIB fallback
      core!.invoke('music.lyrics', {
        'pluginId': track.pluginId,
        'id': track.id,
        'title': track.title,
        'artist': track.artist,
        'extraHash': track.extraHash ?? '',
      }).then((v) {
        if (v is Map && currentTrack?.uid == track.uid) {
          currentLyricsLrc = (v['lrc'] ?? '').toString();
          currentLyricsTrans = (v['trans'] ?? '').toString();
          currentLyricsSource = (v['source'] ?? '').toString();
          notifyListeners();
        }
      }).catchError((_) {});
    } catch (e) {
      showToast('播放歌曲失败：$e');
    }
  }

  Future<void> playNextMusic() async {
    if (musicQueue.isEmpty) return;
    final nextIdx = (musicQueueIndex + 1) % musicQueue.length;
    await playMusicTrack(musicQueue[nextIdx]);
  }

  Future<void> playPrevMusic() async {
    if (musicQueue.isEmpty) return;
    final prevIdx = (musicQueueIndex - 1 + musicQueue.length) % musicQueue.length;
    await playMusicTrack(musicQueue[prevIdx]);
  }

  bool isMusicFavorited(MusicTrack t) => musicFavorites.any((x) => x.uid == t.uid);

  Future<void> toggleMusicFavorite(MusicTrack t) async {
    if (core == null) return;
    final res = await core!.invoke('music.favorite_toggle', t.toJson()) as Map<String, dynamic>;
    await refreshSnapshot();
    showToast(res['favorited'] == true ? '已收藏到音乐典藏' : '已移出音乐典藏');
  }

  Future<void> addNavidromeNas({
    required String name,
    required String serverUrl,
    required String username,
    required String password,
  }) async {
    if (core == null) return;
    try {
      await core!.invoke('music.add_nas', {
        'name': name.trim(),
        'config': {
          'kind': 'navidrome',
          'serverUrl': serverUrl.trim(),
          'username': username.trim(),
          'password': password,
        },
      });
      await refreshSnapshot();
      showToast('已添加 Navidrome NAS 音源');
    } catch (e) {
      showToast('添加 NAS 失败：$e');
    }
  }

  // ==================== Generic Plugin QR Login & Accounts ====================

  Future<QrLoginSession> startQrLogin(String pluginId) async {
    final res = await core!.invoke('plugin.auth_qr_start', {'pluginId': pluginId}) as Map<String, dynamic>;
    return QrLoginSession.fromJson(res);
  }

  Future<Map<String, dynamic>> pollQrLogin(QrLoginSession session) async {
    final res = await core!.invoke('plugin.auth_qr_poll', {
      'pluginId': session.pluginId,
      'token': session.token,
      'extra': session.extra,
    }) as Map<String, dynamic>;
    if (res['status'] == 'confirmed') {
      await refreshSnapshot();
      unawaited(syncAccount(session.pluginId));
      musicHubLoaded = false;
    }
    return res;
  }

  Future<void> syncAccount(String pluginId) async {
    if (core == null) return;
    try {
      final res = await core!.invoke('plugin.account_sync', {'pluginId': pluginId}) as Map<String, dynamic>;
      await refreshSnapshot();
      showToast('云端同步完成：历史 ${res['historySynced']} 条 · 收藏 ${res['favoritesSynced']} 条');
    } catch (e) {
      showToast('账号同步失败：$e');
    }
  }

  Future<void> logoutAccount(String pluginId) async {
    if (core == null) return;
    await core!.invoke('plugin.account_logout', {'pluginId': pluginId});
    await refreshSnapshot();
    showToast('已退出账号');
  }

  // ==================== Plugins, Subscriptions, Search & Library ====================

  Future<void> importUrlSmart(String rawUrl) async {
    final url = rawUrl.trim();
    if (url.isEmpty || core == null) return;
    try {
      if (url.toLowerCase().endsWith('.m3u') || url.toLowerCase().endsWith('.m3u8')) {
        await core!.invoke('tvbox.import_m3u', {'url': url, 'name': '订阅直播源'});
        showToast('已导入 M3U 直播列表');
      } else if (url.toLowerCase().endsWith('.js') || url.contains('plugins.json')) {
        await core!.invoke('music.import_url', {'url': url});
        showToast('已导入音乐插件源');
      } else {
        final res = await core!.invoke('plugin.install_url', {'url': url}) as Map<String, dynamic>;
        final cnt = (res['installed'] as List?)?.length ?? 0;
        showToast('已安装 $cnt 个插件');
      }
      await refreshSnapshot();
      await refreshLogs();
      musicHubLoaded = false;
      if (activeSourceId == null && videoSources.isNotEmpty) {
        await selectHomeSource(videoSources.first.$1);
      }
    } catch (e) {
      showToast('导入失败：$e');
    }
  }

  Future<void> refreshAllSubscriptions() async {
    if (core == null) return;
    try {
      showToast('正在刷新订阅并检查插件更新…');
      final res = await core!.invoke('plugin.refresh_subscriptions') as Map<String, dynamic>;
      await refreshSnapshot();
      await refreshLogs();
      musicHubLoaded = false;
      showToast('订阅已刷新，已更新 ${res['refreshed'] ?? 0} 个插件');
      if (activeSourceId != null) {
        await selectHomeSource(activeSourceId!);
      }
    } catch (e) {
      showToast('刷新订阅失败：$e');
    }
  }

  Future<void> handleDroppedFile(String filePath) async {
    if (core == null) return;
    final lower = filePath.toLowerCase();
    try {
      if (lower.endsWith('.idjplugin')) {
        await core!.invoke('plugin.install_file', {'path': filePath});
        await refreshSnapshot();
        await refreshLogs();
        musicHubLoaded = false;
        showToast('已安装插件包');
        if (activeSourceId == null && videoSources.isNotEmpty) {
          await selectHomeSource(videoSources.first.$1);
        }
      } else if (lower.endsWith('.idjbackup')) {
        final res = await core!.invoke('backup.import_file', {'path': filePath});
        invalidateDiscoverCaches();
        await refreshSnapshot();
        showToast('备份导入完成：$res');
      } else if (lower.endsWith('.js')) {
        final script = await File(filePath).readAsString();
        final proto = script.contains('globalThis.lx') || script.contains('lx.on') ? 'lx' : 'musicfree';
        await core!.invoke('music.import_script', {'script': script, 'protocol': proto});
        await refreshSnapshot();
        showToast('已导入音乐脚本 ($proto)');
      } else if (lower.endsWith('.m3u') || lower.endsWith('.m3u8')) {
        final content = await File(filePath).readAsString();
        await core!.invoke('tvbox.import_m3u', {
          'content': content,
          'name': filePath.split(Platform.pathSeparator).last,
        });
        await refreshSnapshot();
        showToast('已导入本地 M3U 直播源');
      } else if (lower.endsWith('.json')) {
        final content = await File(filePath).readAsString();
        if (content.contains('"sites"')) {
          await core!.invoke('tvbox.import_json', {'content': content});
          await refreshSnapshot();
          showToast('已导入 TVBox 配置');
        } else {
          await core!.invoke('plugin.install_text', {'text': content, 'originUrl': filePath});
          await refreshSnapshot();
          musicHubLoaded = false;
          showToast('已安装插件 JSON');
        }
      } else if (lower.endsWith('.mp4') ||
          lower.endsWith('.mkv') ||
          lower.endsWith('.mov') ||
          lower.endsWith('.ts') ||
          lower.endsWith('.flv')) {
        await playLocalFile(filePath);
      } else {
        showToast('不支持的文件类型：${filePath.split(Platform.pathSeparator).last}');
      }
    } catch (e) {
      showToast('处理文件失败：$e');
    }
  }

  Future<void> togglePlugin(String id, bool enabled) async {
    if (core == null) return;
    await core!.invoke('plugin.toggle', {'id': id, 'enabled': enabled});
    invalidateDiscoverCaches();
    await refreshSnapshot();
  }

  Future<void> removePlugin(String id) async {
    if (core == null) return;
    await core!.invoke('plugin.remove', {'id': id});
    if (activeSourceId == id) {
      activeSourceId = null;
      homeItems = [];
      homeCategories = [];
    }
    invalidateDiscoverCaches();
    await refreshSnapshot();
    showToast('已移除插件');
  }

  Future<void> clearPluginData(String id) async {
    if (core == null) return;
    await core!.invoke('plugin.clear_data', {'id': id});
    invalidateDiscoverCaches();
    await refreshSnapshot();
    showToast('已清空该插件缓存与登录态');
  }

  Future<void> testPlugin(String id) async {
    if (core == null) return;
    try {
      final res = await core!.invoke('plugin.test', {'pluginId': id}) as Map<String, dynamic>;
      await refreshSnapshot();
      await refreshLogs();
      showToast('测试通过：${res['itemCount']} 条内容 (${res['latencyMs']}ms)');
    } catch (e) {
      await refreshLogs();
      showToast('测试失败：$e');
    }
  }

  Future<void> fetchSuggestions(String keyword) async {
    final q = keyword.trim();
    if (core == null || q.isEmpty) {
      searchSuggestions = [];
      notifyListeners();
      return;
    }
    try {
      final res = await core!.invoke('plugin.suggestions', {
        'keyword': q,
        'limit': 6,
      }) as Map<String, dynamic>;
      searchSuggestions = ((res['items'] as List?) ?? const [])
          .map((e) => MediaItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      notifyListeners();
    } catch (_) {}
  }

  void openSearch(String query, {String? pluginId}) {
    final trimmed = query.trim();
    final validPid = (pluginId != null &&
            pluginId.isNotEmpty &&
            videoOnlyPlugins.any((p) => p.id == pluginId && p.hasCap('search')))
        ? pluginId
        : '';
    searchQuery = trimmed;
    searchPluginId = validPid;
    commandPaletteOpen = true;
    notifyListeners();
    if (trimmed.isNotEmpty) {
      searchAllMedia(trimmed, pluginId: validPid);
    } else {
      ensureHotSearchLoaded();
    }
  }

  void setSearchPluginFilter(String pluginId) {
    if (searchPluginId == pluginId) return;
    searchPluginId = pluginId;
    notifyListeners();
    if (searchQuery.trim().isNotEmpty) {
      searchAllMedia(searchQuery, pluginId: pluginId);
    }
  }

  Future<void> ensureHotSearchLoaded() async {
    if (hotSearchItems.isNotEmpty || core == null) return;
    if (homeItems.isNotEmpty) {
      hotSearchItems = homeItems.take(12).toList();
      notifyListeners();
      return;
    }
    final p = rankCapablePlugins.firstOrNull;
    if (p == null) return;
    try {
      final h = await core!.invoke('plugin.home', {'pluginId': p.id}) as Map<String, dynamic>;
      final items = ((h['items'] as List?) ?? const [])
          .map((e) => MediaItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .take(12)
          .toList();
      if (items.isNotEmpty) {
        hotSearchItems = items;
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> searchAllMedia(String keyword, {String? pluginId, bool loadMore = false}) async {
    final q = keyword.trim();
    if (core == null || q.isEmpty) return;
    final pid = pluginId ?? searchPluginId;
    if (loadMore && (loadingMoreSearch || !searchHasMore)) return;

    searchQuery = q;
    searchPluginId = pid;
    if (loadMore) {
      loadingMoreSearch = true;
    } else {
      searchingMedia = true;
      searchPage = 1;
      searchNextCursor = null;
      searchHasMore = false;
      searchResults = [];
    }
    notifyListeners();
    try {
      final page = loadMore ? searchPage + 1 : 1;
      final res = await core!.invoke('plugin.search', {
        'keyword': q,
        'pluginId': pid,
        'page': page,
        if (loadMore && searchNextCursor != null && searchNextCursor!.isNotEmpty)
          'cursor': searchNextCursor,
      }) as Map<String, dynamic>;
      final fetched = ((res['items'] as List?) ?? const [])
          .map((e) => MediaItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      if (loadMore) {
        final seen = searchResults.map((e) => e.sid).toSet();
        final fresh = fetched.where((e) => !seen.contains(e.sid)).toList();
        searchResults = [...searchResults, ...fresh];
        searchHasMore = res['hasMore'] == true && fresh.isNotEmpty;
      } else {
        searchResults = fetched;
        searchHasMore = res['hasMore'] == true && fetched.isNotEmpty;
      }
      searchPage = page;
      searchNextCursor = res['nextCursor']?.toString();
    } catch (e) {
      showToast('聚合搜索失败：$e');
    } finally {
      searchingMedia = false;
      loadingMoreSearch = false;
      notifyListeners();
    }
  }

  Future<void> toggleFavorite(MediaDetail detail) async {
    if (core == null) return;
    final fav = FavoriteMedia(
      sid: detail.sid,
      pluginId: detail.pluginId,
      title: detail.title,
      cover: detail.cover,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    final res = await core!.invoke('favorite.toggle', fav.toJson()) as Map<String, dynamic>;
    final added = res['favorited'] == true;
    unawaited(core!.invoke('plugin.account_set_favorite', {
      'pluginId': detail.pluginId,
      'id': detail.id,
      'seriesId': detail.id,
      'favorited': added,
    }).catchError((_) {}));
    await refreshSnapshot();
    if (floatingVideoActive && Platform.isMacOS && activeDetail?.sid == detail.sid) {
      unawaited(_floatingChannel.invokeMethod('updateFavorite', {'isFavorited': added}).catchError((_) {}));
    }
    showToast(added ? '已加入收藏' : '已取消收藏');
  }

  Future<void> toggleFavoriteItem(MediaItem item) async {
    if (core == null) return;
    final fav = FavoriteMedia(
      sid: item.sid,
      pluginId: item.pluginId,
      title: item.title,
      cover: item.cover,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    final res = await core!.invoke('favorite.toggle', fav.toJson()) as Map<String, dynamic>;
    await refreshSnapshot();
    showToast(res['favorited'] == true ? '已加入收藏' : '已取消收藏');
  }

  Future<void> removeHistory(String sid) async {
    if (core == null) return;
    await core!.invoke('history.remove', {'sid': sid});
    await refreshSnapshot();
  }

  Future<void> clearHistory() async {
    if (core == null) return;
    await core!.invoke('history.clear');
    await refreshSnapshot();
    showToast('已清空观看历史');
  }

  bool isFavorited(String sid) => favorites.any((f) => f.sid == sid);

  Future<void> syncWebDav(Map<String, dynamic>? cfg) async {
    if (core == null) return;
    try {
      await core!.invoke('webdav.sync', {'config': cfg});
      invalidateDiscoverCaches();
      await refreshSnapshot();
      await refreshLogs();
      showToast('WebDAV 双向同步完成');
    } catch (e) {
      showToast('同步失败：$e');
    }
  }

  void _interruptMusicForVideo() {
    if (musicPlaying) {
      _musicWasPlayingBeforeVideo = true;
      _musicInterruptedAt = DateTime.now();
      musicPlayer.pause();
    }
  }

  void _maybeResumeMusicAfterVideo() {
    if (!_musicWasPlayingBeforeVideo) return;
    _musicWasPlayingBeforeVideo = false;
    final elapsed = _musicInterruptedAt != null
        ? DateTime.now().difference(_musicInterruptedAt!)
        : const Duration(minutes: 10);
    if (settings.musicResumePolicy == 'always' ||
        (settings.musicResumePolicy == 'smart' && elapsed.inMinutes <= 3)) {
      musicPlayer.play();
    }
  }

  Future<void> _saveCurrentProgress(Duration pos, {int? overrideDurationMs}) async {
    if (core == null || activeDetail == null || activeDetail!.pluginId == 'local') return;
    final line = activeDetail!.lines.elementAtOrNull(activeLineIndex);
    final ep = line?.episodes.elementAtOrNull(activeEpisodeIndex);
    final durMs = (overrideDurationMs != null && overrideDurationMs > 0)
        ? overrideDurationMs
        : videoPlayer.state.duration.inMilliseconds;
    final prog = WatchProgress(
      sid: activeDetail!.sid,
      pluginId: activeDetail!.pluginId,
      title: activeDetail!.title,
      cover: activeDetail!.cover,
      epIndex: activeEpisodeIndex,
      ep: activeEpisodeIndex + 1,
      sec: pos.inMilliseconds / 1000.0,
      dur: durMs / 1000.0,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      epTitle: ep?.name,
    );
    try {
      await core!.invoke('history.upsert', prog.toJson());
      final now = DateTime.now();
      if (accountProfiles.containsKey(activeDetail!.pluginId) &&
          (_lastCloudReportAt == null || now.difference(_lastCloudReportAt!).inSeconds >= 30)) {
        _lastCloudReportAt = now;
        unawaited(core!.invoke('plugin.account_report_progress', {
          'pluginId': activeDetail!.pluginId,
          'seriesId': activeDetail!.id,
          'episodeId': ep?.id ?? '',
          'episodeNumber': activeEpisodeIndex + 1,
          'positionMs': pos.inMilliseconds,
          'durationMs': durMs,
        }).catchError((_) {}));
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    _toastTimer?.cancel();
    if (floatingVideoActive && Platform.isMacOS) {
      unawaited(_floatingChannel.invokeMethod('close').catchError((_) {}));
    }
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    videoPlayer.dispose();
    musicPlayer.dispose();
    super.dispose();
  }
}
