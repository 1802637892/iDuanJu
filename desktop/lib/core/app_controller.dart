import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';
import 'ffi_bridge.dart';
import 'models.dart';
import 'novel_models.dart';

enum NavTab { home, discover, player, tvbox, comic, novel, music, plugins }

class PendingDomainAuthRequest {
  final String pluginId;
  final String pluginName;
  final String host;
  final String? wildcard;
  final void Function(String? chosenRule) finish;

  const PendingDomainAuthRequest({
    required this.pluginId,
    required this.pluginName,
    required this.host,
    required this.wildcard,
    required this.finish,
  });
}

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

  // 小说（idj1 `type: "novel"`）：PC 只保留书架行 + 按需拉取正文，缓存与云端同步交给插件/手机端。
  String? novelPluginId;
  List<CategoryDef> novelCategories = [];
  String? novelCategoryId;
  String? novelGroup;
  List<NovelItem> novelItems = [];
  int novelPage = 1;
  bool novelHasMore = false;
  bool loadingNovel = false;
  String? novelError;
  NovelItem? novelDetail;
  NovelDetail? novelDetailInfo;
  bool loadingNovelDetail = false;
  String? novelDetailError;
  List<NovelChapterItem> novelChapters = [];
  List<NovelShelfEntry> novelShelf = [];
  NovelContent? novelChapter;
  int novelChapterIndex = 0;
  bool loadingNovelChapter = false;
  String? novelChapterError;
  // 只读书评 / 段评（详情页右栏与阅读器段落共用）
  List<NovelReview> novelReviews = [];
  bool novelReviewsOpen = false;
  bool loadingNovelReviews = false;
  String? novelReviewsError;
  String? _novelReviewsCursor;
  bool novelReviewsHasMore = false;
  int? novelParaIndex;
  dynamic _novelNextOffset;
  String? _novelSessionId;
  String? _novelSearchQuery;
  int _novelGen = 0;
  int _novelDetailGen = 0;
  int _novelChapterGen = 0;
  int _novelAudioGen = 0;
  // 听书（插件 `audioPlay` → media_kit）：一次只播当前章节。
  bool novelAudioOpen = false;
  bool novelAudioLoading = false;
  bool novelAudioPlaying = false;
  String? novelAudioError;
  double novelAudioPosition = 0;
  double novelAudioDuration = 0;
  String? novelAudioToneId;
  List<NovelAudioTone> novelAudioTones = [];
  String? novelAudioUrl;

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
  double videoVolume = 1.0;
  bool videoMuted = false;
  bool loadingPlayer = false;
  bool playerBuffering = false;
  bool videoFirstFrameReady = false;
  bool usingSoftwareFallback = false;
  String? playerError;
  String? activeLiveChannelTitle;
  int _playGen = 0;
  bool _openingVideo = false;
  Timer? _blackScreenWatchdog;
  final Map<String, _CachedEpisodePlay> _episodePlayCache = {};
  final Set<String> prebufferedEpisodeKeys = {};

  // Interactive import / subscription loading state (prevents silent UI freeze on slow networks)
  bool importingSource = false;
  String importingStatusText = '';
  int importingElapsedSec = 0;
  Timer? _importTimer;

  // First-launch onboarding guide state
  bool showOnboarding = false;
  bool sourceManageOpen = false;
  PendingDomainAuthRequest? pendingDomainAuth;
  final Map<String, Future<bool>> _inflightDomainAuth = {};
  final Map<String, DateTime> _deniedDomainAuthUntil = {};
  Future<void> _domainDialogSerial = Future.value();
  // Window & tray state
  bool windowMaximized = false;
  bool windowFullScreen = false;

  // Comic Reader state
  MediaDetail? activeComic;
  int activeComicChapterIndex = 0;
  List<ComicImageItem> comicImages = [];
  String? comicError;
  bool comicDualPage = true;
  bool comicRtl = true;
  bool comicImmersive = false;
  bool loadingComic = false;
  int _homeGen = 0;
  int _comicGen = 0;
  final Map<String, List<ComicImageItem>> _comicChapterCache = {};
  final Set<String> _prefetchingComicChapters = {};
  final Set<String> _prefetchedComicImageUrls = {};

  // TVBox Immersive Theater state
  bool tvImmersive = false;

  // Yimeng Music (`media_kit` audio engine + Unified 5-source Music Hub)
  late final Player musicPlayer;
  late final Player novelAudioPlayer;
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
  String musicSearchQuery = '';
  int musicSearchTrigger = 0;
  double musicVolume = 1.0;
  bool musicMuted = false;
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

  // Source Speed-Test & Folder Session state
  final Map<String, int> sourceLatencyMs = {}; // >0 = ok ms, -1 = failed/timeout
  bool testingSourceSpeed = false;
  String? editingHomeFolderId;
  bool openFolderEditorOnManage = false;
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
        bufferSize: 64 * 1024 * 1024,
      ),
    );
    videoController = VideoController(
      videoPlayer,
      configuration: const VideoControllerConfiguration(
        enableHardwareAcceleration: true,
      ),
    );
    unawaited(_configureMpvProperties(useHardware: true));
    musicPlayer = Player(
      configuration: const PlayerConfiguration(title: 'iDuanJu Music'),
    );
    novelAudioPlayer = Player(
      configuration: const PlayerConfiguration(title: 'iDuanJu 听书'),
    );
    _subs.add(novelAudioPlayer.stream.playing.listen((p) {
      if (_disposed) return;
      novelAudioPlaying = p;
      notifyListeners();
    }));
    _subs.add(novelAudioPlayer.stream.position.listen((pos) {
      if (_disposed) return;
      novelAudioPosition = pos.inMilliseconds / 1000.0;
      notifyListeners();
    }));
    _subs.add(novelAudioPlayer.stream.duration.listen((dur) {
      if (_disposed) return;
      if (dur.inMilliseconds > 0) {
        novelAudioDuration = dur.inMilliseconds / 1000.0;
        notifyListeners();
      }
    }));
    _subs.add(novelAudioPlayer.stream.error.listen((e) {
      if (_disposed) return;
      novelAudioError = e;
      novelAudioLoading = false;
      notifyListeners();
    }));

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
        if (settings.musicPlayMode == 'single' && currentTrack != null) {
          musicPlayer.seek(Duration.zero);
          musicPlayer.play();
        } else {
          playNextMusic();
        }
      }
    }));
    _subs.add(videoPlayer.stream.playing.listen((playing) {
      if (_disposed) return;
      if (playing && musicPlaying) {
        _interruptMusicForVideo();
      }
      if (playing) {
        _checkMarkFirstFrameReady();
      }
      notifyListeners();
    }));
    _subs.add(videoPlayer.stream.buffering.listen((buf) {
      if (_disposed) return;
      if (playerBuffering != buf) {
        playerBuffering = buf;
        notifyListeners();
      }
      if (!buf) {
        _checkMarkFirstFrameReady();
      }
    }));
    _subs.add(videoPlayer.stream.width.listen((w) {
      if (_disposed) return;
      if (w != null && w > 0) {
        _checkMarkFirstFrameReady();
      }
    }));
    _subs.add(videoPlayer.stream.videoParams.listen((vp) {
      if (_disposed) return;
      if ((vp.w ?? 0) > 0 && (vp.h ?? 0) > 0) {
        _checkMarkFirstFrameReady();
      }
    }));
    _subs.add(videoPlayer.stream.error.listen((err) {
      if (_disposed) return;
      final trimmed = err.trim();
      if (trimmed.isEmpty) return;
      // Ignore benign decoder probe messages once video is actively playing past 1s
      if (videoFirstFrameReady && videoPlayer.state.position.inMilliseconds > 1000) {
        return;
      }
      if (!_openingVideo && hasActiveVideo && !floatingVideoActive) {
        unawaited(_handlePlaybackFailure(trimmed, _playGen));
      }
    }));
    _subs.add(videoPlayer.stream.completed.listen((done) {
      if (_disposed) return;
      if (done && !_openingVideo && settings.autoNextEpisode && activeDetail != null && activeLiveChannelTitle == null) {
        final eps = activeDetail!.lines.elementAtOrNull(activeLineIndex)?.episodes ?? const [];
        if (activeEpisodeIndex + 1 < eps.length) {
          playEpisode(activeLineIndex, activeEpisodeIndex + 1);
        }
      }
    }));
    _subs.add(videoPlayer.stream.position.listen((pos) {
      if (_disposed) return;
      if (!videoFirstFrameReady && pos.inMilliseconds >= 50) {
        _checkMarkFirstFrameReady();
      }
      if (activeDetail != null && pos.inSeconds > 0 && pos.inSeconds % 10 == 0) {
        _saveCurrentProgress(pos);
      }
    }));

    if (Platform.isMacOS) {
      _floatingChannel.setMethodCallHandler(_handleFloatingMethodCall);
    }
  }

  Future<void> _configureMpvProperties({required bool useHardware}) async {
    try {
      final platform = videoPlayer.platform;
      if (platform is NativePlayer) {
        // `auto-copy` keeps GPU hardware decode active while safely copying decoded frames
        // to Flutter's ANGLE/OpenGL surface — eliminating intermittent D3D11/VideoToolbox black screens.
        await platform.setProperty('hwdec', useHardware ? 'auto-copy' : 'no');
        await platform.setProperty('keep-open', 'no');
        await platform.setProperty('cache', 'yes');
        await platform.setProperty('demuxer-max-bytes', '67108864');
        await platform.setProperty('demuxer-max-back-bytes', '33554432');
        await platform.setProperty('demuxer-readahead-secs', '30');
        await platform.setProperty('network-timeout', '15');
        await platform.setProperty(
          'demuxer-lavf-o',
          'reconnect=1,reconnect_streamed=1,reconnect_delay_max=3',
        );
      }
    } catch (_) {}
  }

  static bool shouldMarkFirstFrameReady({
    required int width,
    required int height,
    required Duration position,
    required bool buffering,
  }) {
    if (buffering) return false;
    // Wait until initial buffering finishes and playback actually advances instead of lifting
    // the loading curtain merely because playlist metadata / duration arrived.
    if (width > 0 && height > 0) {
      return position.inMilliseconds >= 50;
    }
    return position.inMilliseconds >= 300;
  }

  void _checkMarkFirstFrameReady() {
    if (_disposed || _openingVideo || videoFirstFrameReady || loadingPlayer || !hasActiveVideo) {
      return;
    }
    final w = videoPlayer.state.width ?? videoPlayer.state.videoParams.w ?? 0;
    final h = videoPlayer.state.height ?? videoPlayer.state.videoParams.h ?? 0;
    final pos = videoPlayer.state.position;
    final buffering = videoPlayer.state.buffering;
    if (shouldMarkFirstFrameReady(width: w, height: h, position: pos, buffering: buffering)) {
      videoFirstFrameReady = true;
      playerBuffering = buffering;
      _blackScreenWatchdog?.cancel();
      notifyListeners();
      _schedulePrebufferNextEpisodes(_playGen);
    }
  }

  void _armBlackScreenWatchdog(int gen, {int stage = 0}) {
    _blackScreenWatchdog?.cancel();
    final wait = stage == 0 ? const Duration(milliseconds: 6500) : const Duration(milliseconds: 11500);
    _blackScreenWatchdog = Timer(wait, () {
      if (_disposed || gen != _playGen || videoFirstFrameReady || loadingPlayer || floatingVideoActive) {
        return;
      }
      if (!hasActiveVideo || _activeStreamUrl == null || _activeStreamUrl!.isEmpty) return;
      final w = videoPlayer.state.width ?? videoPlayer.state.videoParams.w ?? 0;
      final h = videoPlayer.state.height ?? videoPlayer.state.videoParams.h ?? 0;
      final pos = videoPlayer.state.position;
      // Only trigger quick GPU black-screen fallback when playback is already advancing without video dimensions.
      if (!usingSoftwareFallback && pos > Duration.zero && (w == 0 || h == 0)) {
        unawaited(_fallbackToSoftwareDecode(gen));
        return;
      }
      // Slow overseas / long-video CDNs may still be buffering segment 0 at 6.5s: allow up to 18s total.
      if (stage == 0 && (videoPlayer.state.buffering || pos == Duration.zero)) {
        _armBlackScreenWatchdog(gen, stage: 1);
        return;
      }
      if (!usingSoftwareFallback) {
        unawaited(_fallbackToSoftwareDecode(gen));
      } else {
        final streams = activePlayResult?.streams ?? const [];
        if (activeStreamIndex + 1 < streams.length) {
          showToast('当前线路加载超时，已自动切换备用线路');
          unawaited(selectStream(activeStreamIndex + 1));
        } else {
          playerBuffering = false;
          playerError = '视频加载超时或出现黑屏，请点击重试或切换清晰度/线路';
          notifyListeners();
        }
      }
    });
  }

  /// Avoid forwarding plugin upstream `httpHeaders` (especially `Host`) to our own 127.0.0.1 loopback proxy,
  /// since Rust `ProxyServer` already injects all upstream headers & cookies cleanly.
  Media _buildVideoMedia(String url, Map<String, String> headers) {
    final isLocalProxy = url.startsWith('http://127.0.0.1:') || url.startsWith('http://localhost:');
    if (isLocalProxy || headers.isEmpty) {
      return Media(url);
    }
    return Media(url, httpHeaders: headers);
  }

  Future<void> _applyMusicEqPreset(String preset) async {
    try {
      final platform = musicPlayer.platform;
      if (platform is NativePlayer) {
        final filter = switch (preset) {
          'bass' => 'lavfi=[equalizer=f=60:width_type=o:w=1.5:g=6,equalizer=f=150:width_type=o:w=1.5:g=4]',
          'pop' => 'lavfi=[equalizer=f=120:width_type=o:w=1.5:g=2,equalizer=f=1000:width_type=o:w=1.5:g=3,equalizer=f=4000:width_type=o:w=1.5:g=3]',
          'rock' => 'lavfi=[equalizer=f=80:width_type=o:w=1.5:g=5,equalizer=f=2500:width_type=o:w=1.5:g=4,equalizer=f=8000:width_type=o:w=1.5:g=4]',
          'jazz' => 'lavfi=[equalizer=f=100:width_type=o:w=1.5:g=3,equalizer=f=600:width_type=o:w=1.5:g=2,equalizer=f=5000:width_type=o:w=1.5:g=-2]',
          'surround' => 'lavfi=[extrastereo=m=1.65]',
          'vocal' => 'lavfi=[equalizer=f=300:width_type=o:w=1.5:g=-2,equalizer=f=1800:width_type=o:w=1.5:g=4,equalizer=f=3500:width_type=o:w=1.5:g=3]',
          _ => '',
        };
        await platform.setProperty('af', filter);
      }
    } catch (_) {}
  }

  Future<void> _fallbackToSoftwareDecode(int gen) async {
    if (_disposed || gen != _playGen || _activeStreamUrl == null || _activeStreamUrl!.isEmpty) return;
    usingSoftwareFallback = true;
    playerBuffering = true;
    notifyListeners();
    await _configureMpvProperties(useHardware: false);
    if (_disposed || gen != _playGen) return;
    _openingVideo = true;
    try {
      await videoPlayer.stop();
      await videoPlayer.open(_buildVideoMedia(_activeStreamUrl!, _activeStreamHeaders));
      await videoPlayer.setRate(effectiveVideoRate);
    } catch (_) {}
    _openingVideo = false;
    if (_disposed || gen != _playGen) return;
    showToast('检测到画面异常，已自动切换软解重试');
    _armBlackScreenWatchdog(gen);
  }

  Future<void> _handlePlaybackFailure(String err, int gen) async {
    if (_disposed || gen != _playGen) return;
    if (!usingSoftwareFallback && _activeStreamUrl != null && _activeStreamUrl!.isNotEmpty) {
      await _fallbackToSoftwareDecode(gen);
      return;
    }
    // If multiple streams exist, auto-try next fallback stream once
    final streams = activePlayResult?.streams ?? const [];
    if (activeStreamIndex + 1 < streams.length) {
      showToast('当前清晰度不可用，已自动切换备用流');
      await selectStream(activeStreamIndex + 1);
      return;
    }
    _blackScreenWatchdog?.cancel();
    playerBuffering = false;
    playerError = '播放失败：$err';
    notifyListeners();
  }

  Future<void> _resetVideoStageForNewPlayback({bool clearPlayCache = false}) async {
    _playGen++;
    _blackScreenWatchdog?.cancel();
    _openingVideo = true;
    videoFirstFrameReady = false;
    playerBuffering = true;
    usingSoftwareFallback = false;
    activePlayResult = null;
    playerError = null;
    if (clearPlayCache) {
      _episodePlayCache.clear();
      prebufferedEpisodeKeys.clear();
    }
    notifyListeners();
    try {
      await videoPlayer.stop();
    } catch (_) {}
    // Restore preferred hardware decode for the fresh stream
    await _configureMpvProperties(useHardware: settings.hardwareDecode);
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
        final gen = ++_playGen;
        _blackScreenWatchdog?.cancel();
        _openingVideo = true;
        videoFirstFrameReady = false;
        playerBuffering = true;
        floatingVideoActive = false;
        if (!isPlayingLive) {
          playbackSpeed = rate;
        }
        musicNowPlayingOpen = false;
        inspectingDetail = null;
        inspectingActor = null;
        activeTab = NavTab.player;
        notifyListeners();
        if (_activeStreamUrl != null && _activeStreamUrl!.isNotEmpty) {
          _interruptMusicForVideo();
          await videoPlayer.stop();
          await videoPlayer.open(
            Media(_activeStreamUrl!, httpHeaders: _activeStreamHeaders),
            play: playing,
          );
          await videoPlayer.setRate(effectiveVideoRate);
          if (posMs > 800) {
            await Future<void>.delayed(const Duration(milliseconds: 220));
            await videoPlayer.seek(Duration(milliseconds: posMs));
          }
          _openingVideo = false;
          _checkMarkFirstFrameReady();
          _armBlackScreenWatchdog(gen);
        } else {
          _openingVideo = false;
          playerBuffering = false;
          notifyListeners();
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
        final gen = ++_playGen;
        _openingVideo = true;
        videoFirstFrameReady = false;
        playerBuffering = true;
        floatingVideoActive = false;
        notifyListeners();
        showToast('独立悬浮窗暂不支持该流格式（$err），已切换为小窗模式');
        activeTab = NavTab.player;
        notifyListeners();
        if (_activeStreamUrl != null && _activeStreamUrl!.isNotEmpty) {
          await videoPlayer.stop();
          await videoPlayer.open(Media(_activeStreamUrl!, httpHeaders: _activeStreamHeaders));
          await videoPlayer.setRate(effectiveVideoRate);
          _openingVideo = false;
          _checkMarkFirstFrameReady();
          _armBlackScreenWatchdog(gen);
        } else {
          _openingVideo = false;
          playerBuffering = false;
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
      core!.onUnauthorizedDomain = requestPluginDomainAuth;
      await refreshSnapshot();
      await refreshLogs();
      playbackSpeed = settings.defaultPlaybackSpeed.clamp(0.5, 3.0);
      videoVolume = settings.videoVolume.clamp(0.0, 1.0).toDouble();
      videoMuted = videoVolume <= 0.001;
      unawaited(videoPlayer.setVolume(effectiveVideoVolume * 100.0).catchError((_) {}));
      await _configureMpvProperties(useHardware: settings.hardwareDecode);
      await _applyMusicEqPreset(settings.musicEqPreset);
      if (!settings.onboardingCompleted) {
        if (plugins.isNotEmpty || maccmsSites.isNotEmpty || musicPlugins.isNotEmpty) {
          // Existing users who already configured sources skip first-launch guide silently
          unawaited(updateSettings(settings.copyWith(onboardingCompleted: true)));
        } else {
          showOnboarding = true;
        }
      }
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

  /// All enabled visible video/shortdrama/comic/MacCMS sources sorted by user custom `homeSourceOrder`.
  List<(String, String, String)> get allVideoSources {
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
    final order = settings.homeSourceOrder;
    if (order.isNotEmpty) {
      final rank = <String, int>{};
      for (int i = 0; i < order.length; i++) {
        rank[order[i]] = i;
      }
      out.sort((a, b) {
        final ra = rank[a.$1] ?? 100000;
        final rb = rank[b.$1] ?? 100000;
        return ra.compareTo(rb);
      });
    }
    return out;
  }

  /// Sources displayed on the Home top bar (excludes sources folded into `hiddenHomeSources`; search still uses all).
  List<(String, String, String)> get videoSources {
    final all = allVideoSources;
    if (settings.hiddenHomeSources.isEmpty) return all;
    final hidden = settings.hiddenHomeSources.toSet();
    return all.where((s) => !hidden.contains(s.$1)).toList();
  }

  Future<void> setHomeSourceOrder(List<String> orderedIds) async {
    await updateSettings(settings.copyWith(homeSourceOrder: orderedIds));
  }

  Future<void> pinHomeSourceToTop(String id) async {
    final ids = allVideoSources.map((s) => s.$1).where((k) => k != id).toList();
    ids.insert(0, id);
    final nextHidden = settings.hiddenHomeSources.where((k) => k != id).toList();
    await updateSettings(settings.copyWith(
      homeSourceOrder: ids,
      hiddenHomeSources: nextHidden,
    ));
  }

  Future<void> setHomeSourceHidden(String id, bool hidden) async {
    final next = List<String>.from(settings.hiddenHomeSources);
    if (hidden) {
      if (!next.contains(id)) next.add(id);
    } else {
      next.remove(id);
    }
    await updateSettings(settings.copyWith(hiddenHomeSources: next));
    if (hidden && activeSourceId == id) {
      final first = videoSources.firstOrNull;
      if (first != null) {
        await selectHomeSource(first.$1);
      }
    }
  }

  Future<void> setHomeSourcesHiddenBatch(Iterable<String> ids, bool hidden) async {
    final target = ids.toSet();
    if (target.isEmpty) return;
    final next = List<String>.from(settings.hiddenHomeSources);
    if (hidden) {
      for (final id in target) {
        if (!next.contains(id)) next.add(id);
      }
    } else {
      next.removeWhere(target.contains);
    }
    await updateSettings(settings.copyWith(hiddenHomeSources: next));
    if (hidden && activeSourceId != null && target.contains(activeSourceId)) {
      final first = videoSources.firstOrNull;
      if (first != null) {
        await selectHomeSource(first.$1);
      }
    }
  }

  Future<void> showAllHomeSources() async {
    await updateSettings(settings.copyWith(hiddenHomeSources: const []));
    if (activeSourceId == null && videoSources.isNotEmpty) {
      await selectHomeSource(videoSources.first.$1);
    }
  }

  Future<void> resetHomeSourceOrder() async {
    await updateSettings(settings.copyWith(homeSourceOrder: const []));
  }

  // ==================== Home Folders, Aliases, Pinned Search & Speed Test ====================

  String displaySourceName(String id, String fallback) {
    final a = settings.homeAliases[id]?.trim();
    return (a != null && a.isNotEmpty) ? a : fallback;
  }

  Future<void> setHomeSourceAlias(String id, String? alias) async {
    final next = Map<String, String>.from(settings.homeAliases);
    final clean = alias?.trim() ?? '';
    if (clean.isEmpty) {
      next.remove(id);
    } else {
      next[id] = clean.length > 24 ? clean.substring(0, 24) : clean;
    }
    await updateSettings(settings.copyWith(homeAliases: next));
  }

  HomeFolderConfig? folderForSource(String sourceId) {
    for (final f in settings.homeFolders) {
      if (f.sourceKeys.contains(sourceId)) return f;
    }
    return null;
  }

  HomeFolderConfig? get activeHomeFolder =>
      activeSourceId == null ? null : folderForSource(activeSourceId!);

  /// Mixed top-bar items: each item is either `('source', sourceId, displayLabel, 0, icon)` or `('folder', folder.id, folder.name, memberCount, folder.icon)`.
  List<({String kind, String id, String label, int count, String icon, List<(String, String, String)> members})> get homeTopBarItems {
    final all = allVideoSources;
    final byId = {for (final s in all) s.$1: s};
    final hidden = settings.hiddenHomeSources.toSet();

    final validFolders = <String, ({HomeFolderConfig cfg, List<(String, String, String)> members})>{};
    final claimedIds = <String>{};
    for (final f in settings.homeFolders) {
      final members = <(String, String, String)>[];
      for (final k in f.sourceKeys) {
        final s = byId[k];
        if (s != null && !claimedIds.contains(k)) {
          claimedIds.add(k);
          members.add((s.$1, displaySourceName(s.$1, s.$2), s.$3));
        }
      }
      if (members.isNotEmpty) {
        validFolders[f.id] = (cfg: f, members: members);
      }
    }

    final rawTokens = <String>[];
    final seenTokens = <String>{};
    for (final f in validFolders.values) {
      final tok = 'folder:${f.cfg.id}';
      if (seenTokens.add(tok)) rawTokens.add(tok);
    }
    for (final s in all) {
      if (!claimedIds.contains(s.$1) && !hidden.contains(s.$1)) {
        if (seenTokens.add(s.$1)) rawTokens.add(s.$1);
      }
    }

    final order = settings.homeSourceOrder;
    if (order.isNotEmpty) {
      final rank = <String, int>{};
      for (int i = 0; i < order.length; i++) {
        rank.putIfAbsent(order[i], () => i);
      }
      rawTokens.sort((a, b) => (rank[a] ?? 100000).compareTo(rank[b] ?? 100000));
    }

    final out = <({String kind, String id, String label, int count, String icon, List<(String, String, String)> members})>[];
    for (final tok in rawTokens) {
      if (tok.startsWith('folder:')) {
        final fid = tok.substring('folder:'.length);
        final entry = validFolders[fid];
        if (entry != null) {
          out.add((
            kind: 'folder',
            id: fid,
            label: entry.cfg.name,
            count: entry.members.length,
            icon: entry.cfg.icon,
            members: entry.members,
          ));
        }
      } else {
        final s = byId[tok];
        if (s != null) {
          out.add((
            kind: 'source',
            id: s.$1,
            label: displaySourceName(s.$1, s.$2),
            count: 0,
            icon: '',
            members: const [],
          ));
        }
      }
    }
    return out;
  }

  Future<void> selectHomeFolder(String folderId) async {
    final item = homeTopBarItems.where((x) => x.kind == 'folder' && x.id == folderId).firstOrNull;
    if (item == null || item.members.isEmpty) return;
    final cfg = settings.homeFolders.where((f) => f.id == folderId).firstOrNull;
    final preferredId = cfg?.lastActiveKey;
    final target = item.members.where((m) => m.$1 == preferredId).firstOrNull ?? item.members.first;
    await selectHomeSource(target.$1);
  }

  Future<void> selectSourceInFolder(String folderId, String sourceId) async {
    final nextFolders = settings.homeFolders.map((f) {
      if (f.id == folderId && f.lastActiveKey != sourceId) {
        return f.copyWith(lastActiveKey: sourceId);
      }
      return f;
    }).toList();
    await updateSettings(settings.copyWith(homeFolders: nextFolders));
    await selectHomeSource(sourceId);
  }

  Future<HomeFolderConfig> createHomeFolder({
    required String name,
    String icon = 'folder',
    required List<String> sourceIds,
    bool locked = false,
  }) async {
    final cleanName = name.trim().isEmpty ? '新建文件夹' : (name.trim().length > 20 ? name.trim().substring(0, 20) : name.trim());
    final keys = sourceIds.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet().toList();
    final fid = 'f_${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
    final cleaned = settings.homeFolders
        .map((f) => f.copyWith(sourceKeys: f.sourceKeys.where((k) => !keys.contains(k)).toList()))
        .where((f) => f.sourceKeys.isNotEmpty)
        .toList();
    final folder = HomeFolderConfig(
      id: fid,
      name: cleanName,
      icon: icon,
      sourceKeys: keys,
      lastActiveKey: keys.firstOrNull,
      locked: locked,
    );
    final nextOrder = ['folder:$fid', ...settings.homeSourceOrder.where((t) => t != 'folder:$fid')];
    final nextHidden = settings.hiddenHomeSources.where((k) => !keys.contains(k)).toList();
    await updateSettings(settings.copyWith(
      homeFolders: [...cleaned, folder],
      homeSourceOrder: nextOrder,
      hiddenHomeSources: nextHidden,
    ));
    return folder;
  }

  Future<void> updateHomeFolder(HomeFolderConfig updated) async {
    final keys = updated.sourceKeys.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet().toList();
    if (keys.isEmpty) {
      await dissolveHomeFolder(updated.id);
      return;
    }
    final nextFolders = <HomeFolderConfig>[];
    for (final f in settings.homeFolders) {
      if (f.id == updated.id) {
        nextFolders.add(updated.copyWith(
          name: updated.name.trim().isEmpty ? '文件夹' : updated.name.trim(),
          sourceKeys: keys,
          lastActiveKey: keys.contains(updated.lastActiveKey) ? updated.lastActiveKey : keys.first,
        ));
      } else {
        final rem = f.sourceKeys.where((k) => !keys.contains(k)).toList();
        if (rem.isNotEmpty) {
          nextFolders.add(f.copyWith(
            sourceKeys: rem,
            lastActiveKey: rem.contains(f.lastActiveKey) ? f.lastActiveKey : rem.first,
          ));
        }
      }
    }
    final nextHidden = settings.hiddenHomeSources.where((k) => !keys.contains(k)).toList();
    await updateSettings(settings.copyWith(homeFolders: nextFolders, hiddenHomeSources: nextHidden));
  }

  Future<void> moveSourceToHomeFolder(String sourceId, String folderId) async {
    final nextFolders = <HomeFolderConfig>[];
    for (final f in settings.homeFolders) {
      if (f.id == folderId) {
        final keys = [...f.sourceKeys.where((k) => k != sourceId), sourceId];
        nextFolders.add(f.copyWith(sourceKeys: keys, lastActiveKey: sourceId));
      } else {
        final rem = f.sourceKeys.where((k) => k != sourceId).toList();
        if (rem.isNotEmpty) {
          nextFolders.add(f.copyWith(sourceKeys: rem, lastActiveKey: rem.contains(f.lastActiveKey) ? f.lastActiveKey : rem.first));
        }
      }
    }
    final nextHidden = settings.hiddenHomeSources.where((k) => k != sourceId).toList();
    await updateSettings(settings.copyWith(homeFolders: nextFolders, hiddenHomeSources: nextHidden));
  }

  Future<void> removeSourceFromHomeFolder(String sourceId) async {
    final nextFolders = <HomeFolderConfig>[];
    for (final f in settings.homeFolders) {
      final rem = f.sourceKeys.where((k) => k != sourceId).toList();
      if (rem.isNotEmpty) {
        nextFolders.add(f.copyWith(sourceKeys: rem, lastActiveKey: rem.contains(f.lastActiveKey) ? f.lastActiveKey : rem.first));
      }
    }
    final aliveFolderTokens = nextFolders.map((f) => 'folder:${f.id}').toSet();
    final nextOrder = settings.homeSourceOrder.where((t) => !t.startsWith('folder:') || aliveFolderTokens.contains(t)).toList();
    await updateSettings(settings.copyWith(homeFolders: nextFolders, homeSourceOrder: nextOrder));
  }

  Future<void> dissolveHomeFolder(String folderId, {bool foldMembers = false}) async {
    final target = settings.homeFolders.where((f) => f.id == folderId).firstOrNull;
    if (target == null) return;
    final nextFolders = settings.homeFolders.where((f) => f.id != folderId).toList();
    final tok = 'folder:$folderId';
    final nextOrder = List<String>.from(settings.homeSourceOrder);
    final pos = nextOrder.indexOf(tok);
    if (pos >= 0) {
      nextOrder.removeAt(pos);
      final ins = target.sourceKeys.where((k) => !nextOrder.contains(k)).toList();
      nextOrder.insertAll(pos.clamp(0, nextOrder.length), ins);
    }
    final nextHidden = List<String>.from(settings.hiddenHomeSources);
    if (foldMembers) {
      for (final k in target.sourceKeys) {
        if (!nextHidden.contains(k)) nextHidden.add(k);
      }
    }
    await updateSettings(settings.copyWith(
      homeFolders: nextFolders,
      homeSourceOrder: nextOrder,
      hiddenHomeSources: nextHidden,
    ));
  }

  Future<void> pinTopBarToken(String token) async {
    final curTokens = homeTopBarItems.map((x) => x.kind == 'folder' ? 'folder:${x.id}' : x.id).toList();
    final nextOrder = [token, ...curTokens.where((t) => t != token), ...settings.homeSourceOrder.where((t) => !curTokens.contains(t) && t != token)];
    final nextHidden = token.startsWith('folder:')
        ? settings.hiddenHomeSources
        : settings.hiddenHomeSources.where((k) => k != token).toList();
    await updateSettings(settings.copyWith(homeSourceOrder: nextOrder, hiddenHomeSources: nextHidden));
  }

  Future<void> autoGroupHomeFolders() async {
    final all = allVideoSources;
    final cmsKeys = maccmsSites.map((e) => e.key).toSet();
    final shorts = all.where((s) => !cmsKeys.contains(s.$1) && s.$3 == 'shortdrama').map((s) => s.$1).toList();
    final vods = all.where((s) => !cmsKeys.contains(s.$1) && s.$3 == 'video').map((s) => s.$1).toList();
    final cms = all.where((s) => cmsKeys.contains(s.$1)).map((s) => s.$1).toList();

    final folders = <HomeFolderConfig>[];
    if (shorts.length >= 2) {
      folders.add(HomeFolderConfig(id: 'f_auto_short', name: '短剧', icon: 'bolt', sourceKeys: shorts, lastActiveKey: shorts.first));
    }
    if (vods.length >= 2) {
      folders.add(HomeFolderConfig(id: 'f_auto_vod', name: '影视', icon: 'film', sourceKeys: vods, lastActiveKey: vods.first));
    }
    if (cms.length >= 2) {
      folders.add(HomeFolderConfig(id: 'f_auto_cms', name: '采集站', icon: 'server', sourceKeys: cms, lastActiveKey: cms.first));
    }
    if (folders.isEmpty) {
      showToast('同类型片源不足 2 个，暂无需自动归组');
      return;
    }
    final order = folders.map((f) => 'folder:${f.id}').toList();
    await updateSettings(settings.copyWith(homeFolders: folders, homeSourceOrder: order, hiddenHomeSources: const []));
    showToast('已按类型一键生成 ${folders.length} 个顶栏文件夹');
  }

  Future<void> disableSourceById(String id) async {
    if (maccmsSites.any((s) => s.key == id)) {
      await toggleMacCmsSite(id, false);
      showToast('已停用采集站');
    } else if (plugins.any((p) => p.id == id)) {
      await togglePlugin(id, false);
      showToast('已停用片源插件');
    }
  }

  Future<void> disableFolderSourcesBatch(String folderId) async {
    final folder = settings.homeFolders.where((f) => f.id == folderId).firstOrNull;
    if (folder == null || folder.sourceKeys.isEmpty) return;
    final cmsSet = maccmsSites.map((s) => s.key).toSet();
    final pIds = <String>[];
    for (final k in folder.sourceKeys) {
      if (cmsSet.contains(k)) {
        await toggleMacCmsSite(k, false);
      } else {
        pIds.add(k);
      }
    }
    for (final pid in pIds) {
      await togglePlugin(pid, false);
    }
    showToast('已停用「${folder.name}」组内 ${folder.sourceKeys.length} 个片源');
  }

  bool isPinnedSearchSource(String id) => settings.pinnedSearchSources.contains(id);

  Future<void> togglePinnedSearchSource(String id) async {
    final cur = List<String>.from(settings.pinnedSearchSources);
    if (cur.contains(id)) {
      cur.remove(id);
    } else {
      cur.insert(0, id);
    }
    await updateSettings(settings.copyWith(pinnedSearchSources: cur));
  }

  Future<void> runSourcesSpeedTest() async {
    if (testingSourceSpeed || core == null) return;
    testingSourceSpeed = true;
    notifyListeners();
    try {
      final all = allVideoSources;
      const chunk = 6;
      for (int i = 0; i < all.length; i += chunk) {
        final slice = all.skip(i).take(chunk).toList();
        await Future.wait(slice.map((s) async {
          final sw = Stopwatch()..start();
          try {
            final res = await core!.invoke('plugin.home', {'pluginId': s.$1}).timeout(const Duration(seconds: 8)) as Map<String, dynamic>;
            sw.stop();
            final items = (res['items'] as List?) ?? const [];
            final cats = (res['categories'] as List?) ?? const [];
            sourceLatencyMs[s.$1] = (items.isNotEmpty || cats.isNotEmpty) ? sw.elapsedMilliseconds.clamp(1, 9999) : -1;
          } catch (_) {
            sourceLatencyMs[s.$1] = -1;
          }
        }));
        notifyListeners();
      }
      final dead = sourceLatencyMs.values.where((v) => v < 0).length;
      showToast(dead > 0 ? '测速完成：发现 $dead 个超时或空结果片源' : '测速完成：全部片源连通正常');
    } finally {
      testingSourceSpeed = false;
      notifyListeners();
    }
  }

  int get deadTestedSourceCount => sourceLatencyMs.entries
      .where((e) => e.value < 0 && allVideoSources.any((s) => s.$1 == e.key))
      .length;

  Future<void> disableDeadTestedSources() async {
    final deadIds = sourceLatencyMs.entries
        .where((e) => e.value < 0)
        .map((e) => e.key)
        .toSet();
    if (deadIds.isEmpty) return;
    final cmsSet = maccmsSites.map((s) => s.key).toSet();
    final pIds = <String>[];
    for (final id in deadIds) {
      if (cmsSet.contains(id)) {
        await toggleMacCmsSite(id, false);
      } else if (plugins.any((p) => p.id == id)) {
        pIds.add(id);
      }
      sourceLatencyMs.remove(id);
    }
    for (final pid in pIds) {
      await togglePlugin(pid, false);
    }
    showToast('已一键停用 ${deadIds.length} 个失效片源');
  }

  Future<void> sortHomeSourcesByLatency() async {
    if (sourceLatencyMs.isEmpty) {
      await runSourcesSpeedTest();
    }
    final all = allVideoSources.map((s) => s.$1).toList();
    all.sort((a, b) {
      final la = sourceLatencyMs[a];
      final lb = sourceLatencyMs[b];
      final va = (la == null || la < 0) ? 999999 : la;
      final vb = (lb == null || lb < 0) ? 999999 : lb;
      return va.compareTo(vb);
    });
    await setHomeSourceOrder(all);
    showToast('已按实测响应延迟从快到慢排序');
  }

  Future<void> completeOnboarding() async {
    showOnboarding = false;
    notifyListeners();
    if (!settings.onboardingCompleted) {
      await updateSettings(settings.copyWith(onboardingCompleted: true));
    }
  }

  void reopenOnboarding() {
    showOnboarding = true;
    notifyListeners();
  }

  void setSourceManageOpen(bool open) {
    if (sourceManageOpen == open) return;
    sourceManageOpen = open;
    notifyListeners();
  }

  Future<void> hideToTray() async {
    try {
      await windowManager.hide();
      showToast('已最小化到系统托盘，点击托盘图标可随时恢复');
    } catch (_) {
      await windowManager.minimize();
    }
  }

  Future<void> restoreFromTray() async {
    try {
      if (await windowManager.isMinimized()) {
        await windowManager.restore();
      }
      await windowManager.show();
      await windowManager.focus();
    } catch (_) {}
  }

  Future<void> quitApp() async {
    try {
      await videoPlayer.stop();
      await musicPlayer.stop();
    } catch (_) {}
    exit(0);
  }

  void setWindowMaximized(bool v) {
    if (windowMaximized == v) return;
    windowMaximized = v;
    notifyListeners();
  }

  void setWindowFullScreen(bool v) {
    if (windowFullScreen == v) return;
    windowFullScreen = v;
    notifyListeners();
  }

  Future<void> togglePlayerFullScreen([bool? force]) async {
    try {
      final actual = await windowManager.isFullScreen();
      final next = force ?? !actual;
      if (next && miniDramaWindowMode) {
        await toggleMiniDramaWindow();
      }
      await windowManager.setFullScreen(next);
      windowFullScreen = next;
      notifyListeners();
    } catch (e) {
      showToast('全屏切换失败：$e');
    }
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
        loginUrl: p.resolvedLoginUrl,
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
        sourceUrl: m.sourceUrl,
        nasKind: m.nasKind,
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
    _episodePlayCache.clear();
    prebufferedEpisodeKeys.clear();
  }

  // ==================== Shell & UI State ====================

  bool get hasActiveVideo => activeDetail != null || activeLiveChannelTitle != null;
  bool get isPlayingLive => activeLiveChannelTitle != null;
  double get effectiveVideoRate => effectiveRateFor(playbackSpeed, isLive: isPlayingLive);
  double get effectiveVideoVolume => videoMuted ? 0.0 : videoVolume.clamp(0.0, 1.0).toDouble();

  static double effectiveRateFor(double speed, {required bool isLive}) =>
      isLive ? 1.0 : speed.clamp(0.5, 3.0).toDouble();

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
    if (windowFullScreen) {
      await togglePlayerFullScreen(false);
    }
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
    final hwChanged = next.hardwareDecode != settings.hardwareDecode;
    final eqChanged = next.musicEqPreset != settings.musicEqPreset;
    final speedChanged = (next.defaultPlaybackSpeed - settings.defaultPlaybackSpeed).abs() > 0.01;
    final volChanged = (next.videoVolume - settings.videoVolume).abs() > 0.005;
    final patch = next.changedFieldsSince(settings);
    settings = next;
    if (speedChanged) {
      playbackSpeed = next.defaultPlaybackSpeed.clamp(0.5, 3.0);
      if (!isPlayingLive) {
        unawaited(videoPlayer.setRate(playbackSpeed).catchError((_) {}));
      }
    }
    if (volChanged) {
      videoVolume = next.videoVolume.clamp(0.0, 1.0).toDouble();
      videoMuted = videoVolume <= 0.001;
      unawaited(videoPlayer.setVolume(effectiveVideoVolume * 100.0).catchError((_) {}));
    }
    notifyListeners();
    if (hwChanged) {
      unawaited(_configureMpvProperties(useHardware: next.hardwareDecode));
    }
    if (eqChanged) {
      unawaited(_applyMusicEqPreset(next.musicEqPreset));
    }
    if (core == null) return;
    try {
      await core!.invoke('settings.update', patch);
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
    if (novelPluginId == null || !novelPlugins.any((p) => p.id == novelPluginId)) {
      novelPluginId = novelPlugins.isEmpty ? null : novelPlugins.first.id;
    }
    notifyListeners();
    await loadNovelShelf();
  }

  // ==================== 小说（idj1 `type: "novel"`） ====================

  List<InstalledPlugin> get novelPlugins =>
      visiblePlugins.where((p) => p.type == 'novel').toList();

  /// 当前小说插件是否声明了某项可选能力（书评、段评、听书…）。
  bool novelCapability(String cap) {
    final pid = novelPluginId;
    if (pid == null) return false;
    for (final p in plugins) {
      if (p.id == pid) return p.capabilities.contains(cap);
    }
    return false;
  }

  List<String> get novelGroups {
    final out = <String>[];
    for (final c in novelCategories) {
      final g = c.resolvedGroup ?? '分类';
      if (!out.contains(g)) out.add(g);
    }
    return out;
  }

  List<CategoryDef> get novelGroupCategories =>
      novelCategories.where((c) => (c.resolvedGroup ?? '分类') == (novelGroup ?? '分类')).toList();

  Future<void> loadNovelShelf() async {
    if (core == null) return;
    try {
      final rows = await core!.invoke('novel.shelf', <String, dynamic>{}) as List;
      novelShelf = rows
          .map((e) => NovelShelfEntry.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      notifyListeners();
    } catch (_) {
      // Shelf is local state only; a corrupt file must not block the tab.
    }
  }

  Future<void> selectNovelPlugin(String id) async {
    if (novelPluginId == id) return;
    _novelGen++;
    novelPluginId = id;
    novelCategories = [];
    novelCategoryId = null;
    novelGroup = null;
    novelItems = [];
    novelPage = 1;
    _novelNextOffset = null;
    _novelSessionId = null;
    _novelSearchQuery = null;
    novelHasMore = false;
    novelError = null;
    closeNovelDetail();
    notifyListeners();
    await loadNovelHome(reset: true);
  }

  /// `home()` 的 categories 决定分组与栏目；`items` 为空时自动进入第一个栏目。
  Future<void> loadNovelHome({bool reset = true}) async {
    final pid = novelPluginId;
    if (core == null || pid == null) return;
    final gen = ++_novelGen;
    loadingNovel = true;
    novelError = null;
    if (reset) {
      novelItems = [];
      novelPage = 1;
      _novelNextOffset = null;
      _novelSessionId = null;
      _novelSearchQuery = null;
      novelHasMore = false;
    }
    notifyListeners();
    try {
      final home = await core!.invoke('novel.home', {'pluginId': pid}) as Map<String, dynamic>;
      if (gen != _novelGen) return;
      novelCategories = ((home['categories'] as List?) ?? const [])
          .map((e) => CategoryDef.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final first = novelCategories.firstOrNull;
      novelGroup = first?.resolvedGroup ?? '分类';
      novelCategoryId = first?.id;
      final items = ((home['items'] as List?) ?? const [])
          .map((e) => NovelItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      if (items.isNotEmpty) {
        novelItems = items;
        novelPage = 2;
        novelHasMore = false;
      } else if (novelCategoryId != null) {
        await _loadNovelCategory(novelCategoryId!, 1, replace: true);
        return;
      }
    } catch (e) {
      if (gen != _novelGen) return;
      novelError = '$e';
    }
    if (gen == _novelGen) {
      loadingNovel = false;
      notifyListeners();
    }
  }

  Future<void> selectNovelCategory(String id) async {
    final cat = novelCategories.where((c) => c.id == id).firstOrNull;
    final targetGroup = cat?.resolvedGroup ?? '分类';
    if (novelCategoryId == id && novelGroup == targetGroup && _novelSearchQuery == null) return;
    novelGroup = targetGroup;
    novelCategoryId = id;
    _novelNextOffset = null;
    _novelSessionId = null;
    _novelSearchQuery = null;
    await _loadNovelCategory(id, 1, replace: true);
  }

  Future<void> loadMoreNovel() async {
    if (loadingNovel || !novelHasMore) return;
    final sq = _novelSearchQuery;
    if (sq != null && sq.isNotEmpty) {
      await _loadNovelSearch(sq, novelPage, replace: false);
      return;
    }
    final cat = novelCategoryId;
    if (cat == null) return;
    await _loadNovelCategory(cat, novelPage, replace: false);
  }

  Future<void> _loadNovelCategory(String categoryId, int page, {required bool replace}) async {
    final pid = novelPluginId;
    if (core == null || pid == null) return;
    final gen = ++_novelGen;
    loadingNovel = true;
    novelError = null;
    if (replace) {
      _novelNextOffset = null;
      _novelSessionId = null;
    }
    notifyListeners();
    try {
      final res = await core!.invoke('novel.category', {
        'pluginId': pid,
        'categoryId': categoryId,
        'page': page,
        if (!replace && _novelNextOffset != null) 'offset': _novelNextOffset,
        if (!replace && _novelSessionId != null) 'sessionId': _novelSessionId,
      }) as Map<String, dynamic>;
      if (gen != _novelGen) return;
      final fresh = ((res['items'] as List?) ?? const [])
          .map((e) => NovelItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final base = replace ? <NovelItem>[] : novelItems;
      final seen = base.map((x) => x.id).toSet();
      final added = fresh.where((x) => seen.add(x.id)).toList();
      novelItems = base + added;
      _novelNextOffset = res['nextOffset'];
      final sid = res['sessionId']?.toString();
      if (sid != null && sid.isNotEmpty) _novelSessionId = sid;
      novelHasMore = res['hasMore'] == true && added.isNotEmpty;
      novelPage = page + 1;
    } catch (e) {
      if (gen != _novelGen) return;
      novelError = '$e';
    }
    if (gen == _novelGen) {
      loadingNovel = false;
      notifyListeners();
    }
  }

  Future<void> searchNovel(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return;
    _novelSearchQuery = kw;
    novelCategoryId = null;
    _novelNextOffset = null;
    _novelSessionId = null;
    await _loadNovelSearch(kw, 1, replace: true);
  }

  Future<void> _loadNovelSearch(String keyword, int page, {required bool replace}) async {
    final pid = novelPluginId;
    if (core == null || pid == null) return;
    final gen = ++_novelGen;
    loadingNovel = true;
    novelError = null;
    notifyListeners();
    try {
      final res = await core!.invoke('novel.search', {
        'pluginId': pid,
        'keyword': keyword,
        'page': page,
      }) as Map<String, dynamic>;
      if (gen != _novelGen) return;
      final fresh = ((res['items'] as List?) ?? const [])
          .map((e) => NovelItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final base = replace ? <NovelItem>[] : novelItems;
      final seen = base.map((x) => x.id).toSet();
      final added = fresh.where((x) => seen.add(x.id)).toList();
      novelItems = base + added;
      novelHasMore = res['hasMore'] == true && added.isNotEmpty;
      novelPage = page + 1;
    } catch (e) {
      if (gen != _novelGen) return;
      novelError = '$e';
    }
    if (gen == _novelGen) {
      loadingNovel = false;
      notifyListeners();
    }
  }

  Future<void> openNovelDetail(NovelItem item) async {
    final pid = novelPluginId;
    if (core == null || pid == null) return;
    final gen = ++_novelDetailGen;
    novelDetail = item;
    novelDetailInfo = null;
    novelChapters = [];
    novelDetailError = null;
    novelReviews = [];
    novelReviewsOpen = false;
    novelParaIndex = null;
    loadingNovelDetail = true;
    notifyListeners();
    try {
      final detail = await core!.invoke('novel.detail', {
        'pluginId': pid,
        'bookId': item.id,
      }) as Map<String, dynamic>;
      if (gen != _novelDetailGen) return;
      novelDetailInfo = NovelDetail.fromJson(detail);
      final inline = ((detail['chapters'] as List?) ?? const [])
          .map((e) => NovelChapterItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      if (inline.isNotEmpty) {
        novelChapters = inline;
      } else {
        final acc = <NovelChapterItem>[];
        final seen = <String>{};
        final seenCursors = <String>{};
        var chPage = 1;
        String? cursor;
        for (var round = 0; round < 50; round++) {
          final res = await core!.invoke('novel.chapters', {
            'pluginId': pid,
            'bookId': item.id,
            'page': chPage,
            if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
          }) as Map<String, dynamic>;
          if (gen != _novelDetailGen) return;
          final rows = ((res['chapters'] as List?) ?? const [])
              .map((e) => NovelChapterItem.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList();
          var added = 0;
          for (final ch in rows) {
            if (seen.add(ch.id)) {
              acc.add(ch);
              added++;
            }
          }
          if (res['hasMore'] != true || added == 0) break;
          final next = res['nextCursor']?.toString().trim();
          if (next != null && next.isNotEmpty) {
            if (!seenCursors.add(next)) break;
            cursor = next;
          } else {
            cursor = null;
          }
          chPage++;
        }
        novelChapters = acc;
      }
    } catch (e) {
      if (gen != _novelDetailGen) return;
      novelDetailError = '$e';
    }
    if (gen == _novelDetailGen) {
      loadingNovelDetail = false;
      notifyListeners();
    }
  }

  void closeNovelDetail() {
    _novelDetailGen++;
    _novelChapterGen++;
    unawaited(closeNovelAudio());
    novelDetail = null;
    novelDetailInfo = null;
    novelChapters = [];
    novelDetailError = null;
    novelChapter = null;
    novelChapterError = null;
    novelParaIndex = null;
    novelReviewsOpen = false;
    novelReviews = [];
    novelReviewsError = null;
    _novelReviewsCursor = null;
    novelReviewsHasMore = false;
    loadingNovelChapter = false;
    notifyListeners();
  }

  void closeNovelReader() {
    _novelChapterGen++;
    unawaited(closeNovelAudio());
    novelChapter = null;
    novelChapterError = null;
    novelParaIndex = null;
    novelReviewsOpen = false;
    novelReviews = [];
    novelReviewsError = null;
    _novelReviewsCursor = null;
    novelReviewsHasMore = false;
    loadingNovelChapter = false;
    notifyListeners();
  }

  /// 正文按需拉取；同时把阅读位置写回本地书架（`pluginId + bookId` 为键）。
  Future<void> openNovelChapter(int index) async {
    final pid = novelPluginId;
    final book = novelDetail;
    if (core == null || pid == null || book == null || novelChapters.isEmpty) return;
    final gen = ++_novelChapterGen;
    final safe = index.clamp(0, novelChapters.length - 1);
    final chapter = novelChapters[safe];
    novelChapterIndex = safe;
    novelParaIndex = null;
    novelReviewsOpen = false;
    novelReviews = [];
    novelReviewsError = null;
    novelChapterError = null;
    loadingNovelChapter = true;
    if (novelChapter != null) novelChapter = null;
    notifyListeners();
    try {
      final content = await core!.invoke('novel.content', {
        'pluginId': pid,
        'bookId': book.id,
        'chapterId': chapter.id,
      }) as Map<String, dynamic>;
      if (gen != _novelChapterGen) return;
      novelChapter = NovelContent.fromJson(content);
      await _upsertNovelShelf(book, chapter, safe);
      if (novelAudioOpen) {
        await openNovelAudio();
      }
    } catch (e) {
      if (gen != _novelChapterGen) return;
      novelChapterError = '$e';
    }
    if (gen == _novelChapterGen) {
      loadingNovelChapter = false;
      notifyListeners();
    }
  }

  Future<void> _upsertNovelShelf(NovelItem book, NovelChapterItem chapter, int index) async {
    final pid = novelPluginId;
    if (core == null || pid == null) return;
    final total = novelChapters.length;
    final ratio = total <= 0 ? 0.0 : (index + 1) / total;
    try {
      await core!.invoke('novel.shelf_upsert', {
        'pluginId': pid,
        'bookId': book.id,
        'title': book.title,
        'author': book.author,
        'cover': book.cover,
        'chapterId': chapter.id,
        'chapterIndex': index,
        'chapterTitle': chapter.title,
        'chapterCount': total,
        'progressRatio': ratio,
      });
      await loadNovelShelf();
      if (accountProfiles.containsKey(pid) && novelCapability('accountReportNovelProgress')) {
        unawaited(core!.invoke('novel.report_progress', {
          'pluginId': pid,
          'bookId': book.id,
          'chapterId': chapter.id,
          'chapterIndex': index,
          'progressRatio': ratio,
          'readAtMs': DateTime.now().millisecondsSinceEpoch,
        }).catchError((_) => null));
      }
    } catch (_) {
      // 本地书架写失败不影响阅读本身。
    }
  }

  /// 清掉本机缓存的章节正文（`pluginId` 为空 = 所有小说插件）。
  Future<int> clearNovelCache({String? pluginId}) async {
    if (core == null) return 0;
    try {
      final res = await core!.invoke('novel.clear_cache', {
        'pluginId': ?pluginId,
      }) as Map<String, dynamic>;
      final removed = (res['removed'] as num?)?.toInt() ?? 0;
      showToast('已清理 $removed 章缓存');
      return removed;
    } catch (e) {
      showToast('清理缓存失败：$e');
      return 0;
    }
  }

  Future<void> removeNovelShelfEntry(NovelShelfEntry row) async {
    if (core == null) return;
    try {
      await core!.invoke('novel.shelf_remove', {'pluginId': row.pluginId, 'bookId': row.bookId});
      if (accountProfiles.containsKey(row.pluginId) &&
          plugins.any((p) => p.id == row.pluginId && p.capabilities.contains('accountSetBookshelf'))) {
        unawaited(core!.invoke('novel.set_bookshelf', {
          'pluginId': row.pluginId,
          'bookId': row.bookId,
          'inShelf': false,
        }).catchError((_) => null));
      }
    } catch (_) {}
    await loadNovelShelf();
  }

  /// 从书架行继续阅读：切到对应插件 → 打开详情 → 跳到上次章节。
  Future<void> resumeNovelShelfEntry(NovelShelfEntry row) async {
    if (novelPluginId != row.pluginId) {
      novelPluginId = row.pluginId;
      await loadNovelHome(reset: true);
    }
    await openNovelDetail(NovelItem(id: row.bookId, pluginId: row.pluginId, title: row.title, author: row.author, cover: row.cover));
    if (novelChapters.isNotEmpty) {
      await openNovelChapter(row.chapterIndex.clamp(0, novelChapters.length - 1));
    }
  }

  // ==================== 听书（插件 `audioPlay`） ====================

  bool get novelAudioAvailable =>
      novelCapability('audioPlay') && novelDetail != null && novelChapters.isNotEmpty;

  /// 打开听书条并播放当前章节；已打开时切章会重新取址。
  Future<void> openNovelAudio() async {
    final pid = novelPluginId;
    final book = novelDetail;
    if (core == null || pid == null || book == null || novelChapters.isEmpty) return;
    final gen = ++_novelAudioGen;
    novelAudioOpen = true;
    novelAudioError = null;
    novelAudioLoading = true;
    notifyListeners();
    try {
      final chapter = novelChapters[novelChapterIndex.clamp(0, novelChapters.length - 1)];
      final res = await core!.invoke('novel.audio', {
        'pluginId': pid,
        'bookId': book.id,
        'chapterId': chapter.id,
        if (novelAudioToneId != null) 'toneId': novelAudioToneId,
      }) as Map<String, dynamic>;
      if (gen != _novelAudioGen) return;
      final url = (res['url'] ?? '').toString();
      if (url.isEmpty) throw StateError('插件没有返回音频地址');
      final headers = ((res['headers'] as Map?) ?? const {}).map((k, v) => MapEntry(k.toString(), v.toString()));
      final tones = ((res['tones'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => NovelAudioTone(
                id: (e['id'] ?? '').toString(),
                name: (e['name'] ?? '').toString(),
              ))
          .where((t) => t.id.isNotEmpty && t.name.isNotEmpty)
          .toList();
      if (tones.isNotEmpty) novelAudioTones = tones;
      novelAudioUrl = url;
      novelAudioPosition = 0;
      novelAudioDuration = ((res['durationMs'] as num?)?.toDouble() ?? 0) / 1000.0;
      // 音频仲裁：听书开播时暂停音乐与视频，避免双声道重叠。
      unawaited(musicPlayer.pause());
      unawaited(videoPlayer.pause());
      await novelAudioPlayer.open(Media(url, httpHeaders: headers));
      if (gen != _novelAudioGen) return;
      await novelAudioPlayer.play();
    } catch (e) {
      if (gen != _novelAudioGen) return;
      novelAudioError = '$e';
      // 保持听书条展开以便呈现错误原因与重试入口。
    }
    if (gen == _novelAudioGen) {
      novelAudioLoading = false;
      notifyListeners();
    }
  }

  Future<void> toggleNovelAudioPlay() async {
    if (!novelAudioOpen || novelAudioError != null || novelAudioUrl == null) {
      await openNovelAudio();
      return;
    }
    if (novelAudioPlaying) {
      await novelAudioPlayer.pause();
    } else {
      unawaited(musicPlayer.pause());
      unawaited(videoPlayer.pause());
      await novelAudioPlayer.play();
    }
    notifyListeners();
  }

  Future<void> closeNovelAudio() async {
    _novelAudioGen++;
    novelAudioOpen = false;
    novelAudioError = null;
    novelAudioPlaying = false;
    novelAudioPosition = 0;
    novelAudioDuration = 0;
    novelAudioTones = [];
    novelAudioUrl = null;
    await novelAudioPlayer.stop();
    notifyListeners();
  }

  Future<void> seekNovelAudio(double seconds) async {
    if (!novelAudioOpen) return;
    await novelAudioPlayer.seek(Duration(milliseconds: (seconds * 1000).round()));
  }

  Future<void> selectNovelAudioTone(String toneId) async {
    novelAudioToneId = toneId;
    if (novelAudioOpen) await openNovelAudio();
  }

  /// 详情页右栏：书评（只读）。`reset=false` 表示继续翻页。
  Future<void> openNovelReviews({bool reset = true}) async {
    final pid = novelPluginId;
    final book = novelDetail;
    if (core == null || pid == null || book == null) return;
    if (!novelCapability('reviews')) return;
    novelReviewsOpen = true;
    if (loadingNovelReviews) return;
    loadingNovelReviews = true;
    novelReviewsError = null;
    if (reset) {
      novelReviews = [];
      _novelReviewsCursor = null;
      novelReviewsHasMore = false;
    }
    notifyListeners();
    try {
      final res = await core!.invoke('novel.reviews', {
        'pluginId': pid,
        'bookId': book.id,
        'page': reset ? 1 : (novelReviews.length ~/ 20) + 2,
        if (!reset && _novelReviewsCursor != null) 'cursor': _novelReviewsCursor,
      }) as Map<String, dynamic>;
      final page = NovelReviewPage.fromJson(res);
      final seen = novelReviews.map((r) => r.id).toSet();
      novelReviews = reset ? page.items : novelReviews + page.items.where((r) => seen.add(r.id)).toList();
      _novelReviewsCursor = page.nextCursor;
      novelReviewsHasMore = page.hasMore;
    } catch (e) {
      novelReviewsError = '$e';
    }
    loadingNovelReviews = false;
    notifyListeners();
  }

  void closeNovelReviews() {
    novelReviewsOpen = false;
    novelReviews = [];
    novelReviewsError = null;
    _novelReviewsCursor = null;
    novelReviewsHasMore = false;
    notifyListeners();
  }

  /// 阅读器里点某一段：拉这一段的段评（只读）。
  Future<void> toggleNovelParagraphComments(int paraIndex) async {
    if (novelParaIndex == paraIndex) {
      closeNovelParagraphComments();
      return;
    }
    novelParaIndex = paraIndex;
    await _loadNovelParagraphComments(paraIndex, reset: true);
  }

  Future<void> reloadNovelParagraphComments() async {
    final para = novelParaIndex;
    if (para == null) return;
    await _loadNovelParagraphComments(para, reset: true);
  }

  Future<void> loadMoreNovelParagraphComments() async {
    final para = novelParaIndex;
    if (para == null || loadingNovelReviews || !novelReviewsHasMore) return;
    await _loadNovelParagraphComments(para, reset: false);
  }

  Future<void> _loadNovelParagraphComments(int paraIndex, {required bool reset}) async {
    final pid = novelPluginId;
    final book = novelDetail;
    if (core == null || pid == null || book == null || novelChapters.isEmpty) return;
    novelReviewsOpen = true;
    novelReviewsError = null;
    if (reset) {
      novelReviews = [];
      _novelReviewsCursor = null;
      novelReviewsHasMore = false;
    }
    loadingNovelReviews = true;
    notifyListeners();
    try {
      final res = await core!.invoke('novel.paragraph_comments', {
        'pluginId': pid,
        'bookId': book.id,
        'chapterId': novelChapters[novelChapterIndex.clamp(0, novelChapters.length - 1)].id,
        'paraIndex': paraIndex,
        if (!reset && _novelReviewsCursor != null) 'cursor': _novelReviewsCursor,
      }) as Map<String, dynamic>;
      if (novelParaIndex != paraIndex) return;
      final page = NovelReviewPage.fromJson(res);
      final seen = novelReviews.map((r) => r.id).toSet();
      novelReviews = reset ? page.items : novelReviews + page.items.where((r) => seen.add(r.id)).toList();
      _novelReviewsCursor = page.nextCursor;
      novelReviewsHasMore = page.hasMore;
    } catch (e) {
      if (novelParaIndex != paraIndex) return;
      novelReviewsError = '$e';
    }
    if (novelParaIndex == paraIndex) {
      loadingNovelReviews = false;
      notifyListeners();
    }
  }

  void closeNovelParagraphComments() {
    novelParaIndex = null;
    novelReviewsOpen = false;
    novelReviews = [];
    novelReviewsError = null;
    _novelReviewsCursor = null;
    novelReviewsHasMore = false;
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
    final gen = ++_homeGen;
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
      if (gen != _homeGen) return;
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
        activeCategoryId = homeCategories.where((c) => c.isHome).firstOrNull?.id ??
            visibleHomeSubCategories.firstOrNull?.id ??
            homeCategories.first.id;
        homeHasMore = true;
      }
      if (homeItems.isEmpty && activeCategoryId != null) {
        await selectHomeCategory(activeCategoryId!, generation: gen);
      }
    } catch (e) {
      if (gen != _homeGen) return;
      homeError = e.toString();
      homeItems = [];
    } finally {
      if (gen == _homeGen) {
        loadingHome = false;
        notifyListeners();
      }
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

  Future<void> selectHomeCategory(String categoryId, {int? generation}) async {
    if (core == null || activeSourceId == null) return;
    final gen = generation ?? ++_homeGen;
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
      if (gen != _homeGen) return;
      homeItems = ((res['items'] as List?) ?? const [])
          .map((e) => MediaItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      homeOffset = (res['nextOffset'] as num?)?.toInt() ?? homeItems.length;
      homeSessionId = res['sessionId']?.toString();
      homeHasMore = res['hasMore'] == true;
    } catch (e) {
      if (gen != _homeGen) return;
      homeError = e.toString();
    } finally {
      if (gen == _homeGen) {
        loadingHome = false;
        notifyListeners();
      }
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
      var detailJson = await core!.invoke('plugin.detail', {
        'pluginId': item.pluginId,
        'id': item.id,
      }) as Map<String, dynamic>;
      final unauthMedia = (detailJson['unauthorizedMediaDomains'] as List?)
              ?.map((e) => e.toString().trim())
              .where((s) => s.isNotEmpty)
              .toList() ??
          const <String>[];
      if (unauthMedia.isNotEmpty) {
        var anyGranted = false;
        for (final host in unauthMedia.take(3)) {
          if (await requestPluginDomainAuth(item.pluginId, host)) {
            anyGranted = true;
          }
        }
        if (anyGranted) {
          detailJson = await core!.invoke('plugin.detail', {
            'pluginId': item.pluginId,
            'id': item.id,
          }) as Map<String, dynamic>;
        }
      }
      inspectingDetail = MediaDetail.fromJson(detailJson);
    } catch (e) {
      detailError = e.toString();
    } finally {
      loadingDetail = false;
      notifyListeners();
    }
  }

  List<(String, String, String)> switchableSourcesFor(String currentPluginId) {
    return allVideoSources
        .where((s) => s.$3 != 'comic' && s.$1 != currentPluginId)
        .take(12)
        .toList();
  }

  String sourceDisplayNameFor(String pluginId) {
    final hit = allVideoSources.where((s) => s.$1 == pluginId).firstOrNull;
    if (hit != null) return displaySourceName(hit.$1, hit.$2);
    final p = plugins.where((x) => x.id == pluginId).firstOrNull;
    if (p != null) return displaySourceName(p.id, p.name);
    final m = maccmsSites.where((x) => x.key == pluginId).firstOrNull;
    if (m != null) return displaySourceName(m.key, m.name);
    return pluginId;
  }

  Future<void> switchDetailSource(MediaDetail from, MediaItem to) async {
    if (core != null) {
      final prevProg = history.where((h) => h.sid == from.sid).firstOrNull;
      final existingTarget = history.where((h) => h.sid == to.sid).firstOrNull;
      if (prevProg != null && existingTarget == null) {
        final aligned = WatchProgress(
          sid: to.sid,
          pluginId: to.pluginId,
          title: to.title,
          cover: to.cover,
          epIndex: math.max(0, prevProg.ep - 1),
          ep: math.max(1, prevProg.ep),
          sec: prevProg.sec,
          dur: prevProg.dur,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
          epTitle: prevProg.epTitle,
        );
        try {
          await core!.invoke('history.upsert', aligned.toJson());
          await refreshSnapshot();
        } catch (_) {}
      }
    }
    await openDetail(to);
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
    final isNewDrama = activeDetail?.sid != detail.sid;
    await _resetVideoStageForNewPlayback(clearPlayCache: isNewDrama);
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
      _openingVideo = false;
      playerBuffering = false;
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
    final incomingSid = '${item.pluginId}:${item.id}';
    final isNewDrama = activeDetail?.sid != incomingSid;
    await _resetVideoStageForNewPlayback(clearPlayCache: isNewDrama);
    final gen = _playGen;
    final isShort = item.kind == 'shortdrama' ||
        plugins.any((p) => p.id == item.pluginId && p.type == 'shortdrama');
    verticalDramaMode = isShort;
    activeLiveChannelTitle = null;
    inspectingDetail = null;
    inspectingActor = null;
    // Immediately replace activeDetail with a lightweight shell for the new item so the stage
    // shows Drama B's title & cover curtain instead of Drama A's title/frame while fetching detail!
    activeDetail = MediaDetail(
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
    activeTab = NavTab.player;
    loadingPlayer = true;
    playerError = null;
    notifyListeners();
    try {
      final detailJson = await core!.invoke('plugin.detail', {
        'pluginId': item.pluginId,
        'id': item.id,
      }) as Map<String, dynamic>;
      if (_disposed || gen != _playGen) return;
      activeDetail = MediaDetail.fromJson(detailJson);
      activeLineIndex = 0;
      final prev = history.where((h) => h.sid == activeDetail!.sid).firstOrNull;
      activeEpisodeIndex = prev?.epIndex ?? 0;
      if (activeDetail!.lines.isNotEmpty && activeDetail!.lines.first.episodes.isNotEmpty) {
        final eps = activeDetail!.lines.first.episodes;
        if (activeEpisodeIndex >= eps.length) activeEpisodeIndex = 0;
        await playEpisode(0, activeEpisodeIndex);
      } else {
        _openingVideo = false;
        playerBuffering = false;
        playerError = '未找到可播放分集';
      }
    } catch (e) {
      if (_disposed || gen != _playGen) return;
      _openingVideo = false;
      playerBuffering = false;
      playerError = e.toString();
    } finally {
      if (!_disposed && gen == _playGen) {
        loadingPlayer = false;
        notifyListeners();
      }
    }
  }

  Future<void> playEpisode(int lineIdx, int epIdx, {bool bypassCache = false, bool forceSoftware = false}) async {
    if (core == null || activeDetail == null) return;
    if (lineIdx >= activeDetail!.lines.length) return;
    final detail = activeDetail!;
    final line = detail.lines[lineIdx];
    if (epIdx < 0 || epIdx >= line.episodes.length) return;

    _playGen++;
    final gen = _playGen;
    _blackScreenWatchdog?.cancel();
    _openingVideo = true;
    activeLineIndex = lineIdx;
    activeEpisodeIndex = epIdx;
    videoFirstFrameReady = false;
    playerBuffering = true;
    usingSoftwareFallback = forceSoftware;
    playerError = null;

    final cacheKey = '${detail.sid}:$lineIdx:$epIdx';
    final cached = bypassCache ? null : _episodePlayCache[cacheKey];
    final cacheValid = cached != null &&
        DateTime.now().difference(cached.fetchedAt).inMinutes < 8 &&
        cached.result.streams.isNotEmpty;

    loadingPlayer = !cacheValid;
    notifyListeners();

    if (!floatingVideoActive) {
      try {
        await videoPlayer.stop();
      } catch (_) {}
      await _configureMpvProperties(useHardware: forceSoftware ? false : settings.hardwareDecode);
      if (_disposed || gen != _playGen) return;
    }

    final ep = line.episodes[epIdx];
    try {
      final PlayResult playRes;
      if (cacheValid) {
        playRes = cached.result;
      } else {
        final resJson = await core!.invoke('plugin.play', {
          'pluginId': detail.pluginId,
          'id': detail.id,
          'episodeId': ep.id,
          'line': line.name,
        }) as Map<String, dynamic>;
        if (_disposed || gen != _playGen) return;
        playRes = PlayResult.fromJson(resJson);
        if (playRes.streams.isNotEmpty) {
          _episodePlayCache[cacheKey] = _CachedEpisodePlay(playRes, DateTime.now());
          prebufferedEpisodeKeys.add(cacheKey);
        }
      }

      activePlayResult = playRes;
      activeStreamIndex = 0;
      loadingPlayer = false;
      if (activePlayResult!.streams.isEmpty) {
        _openingVideo = false;
        playerBuffering = false;
        playerError = '插件未返回有效播放流';
      } else {
        final stream = activePlayResult!.streams.first;
        _activeStreamUrl = stream.playableUrl;
        _activeStreamHeaders = stream.headers;
        _interruptMusicForVideo();
        if (floatingVideoActive && Platform.isMacOS) {
          _openingVideo = false;
          videoFirstFrameReady = true;
          playerBuffering = false;
          await _floatingChannel.invokeMethod('loadEpisode', {
            'url': stream.playableUrl,
            'headers': stream.headers,
            'title': detail.title,
            'episodeTitle': ep.name,
            'episodeIndex': epIdx,
            'episodeCount': line.episodes.length,
            'episodeNames': line.episodes.map((e) => e.name).toList(),
            'isFavorited': isFavorited(detail.sid),
            'positionMs': 0,
            'rate': playbackSpeed,
            'isVertical': verticalDramaMode,
          });
          _schedulePrebufferNextEpisodes(gen);
        } else {
          await videoPlayer.open(_buildVideoMedia(stream.playableUrl, stream.headers));
          if (_disposed || gen != _playGen) return;
          await videoPlayer.setRate(playbackSpeed);
          _openingVideo = false;
          _checkMarkFirstFrameReady();
          _armBlackScreenWatchdog(gen);
          // Start warming upcoming episodes in parallel once current stream is opened
          _schedulePrebufferNextEpisodes(gen);
        }
        await _saveCurrentProgress(Duration.zero);
      }
    } catch (e) {
      if (_disposed || gen != _playGen) return;
      _openingVideo = false;
      playerBuffering = false;
      playerError = e.toString();
    } finally {
      if (!_disposed && gen == _playGen) {
        loadingPlayer = false;
        notifyListeners();
      }
    }
  }

  Future<void> retryPlayback({bool forceSoftware = false}) async {
    if (activeDetail != null && activeDetail!.pluginId != 'local') {
      await playEpisode(
        activeLineIndex,
        activeEpisodeIndex,
        bypassCache: true,
        forceSoftware: forceSoftware,
      );
    } else if (_activeStreamUrl != null && _activeStreamUrl!.isNotEmpty) {
      final gen = ++_playGen;
      _openingVideo = true;
      videoFirstFrameReady = false;
      playerBuffering = true;
      playerError = null;
      usingSoftwareFallback = forceSoftware;
      notifyListeners();
      await videoPlayer.stop();
      await _configureMpvProperties(useHardware: forceSoftware ? false : settings.hardwareDecode);
      await videoPlayer.open(Media(_activeStreamUrl!, httpHeaders: _activeStreamHeaders));
      await videoPlayer.setRate(effectiveVideoRate);
      _openingVideo = false;
      _armBlackScreenWatchdog(gen);
    }
  }

  void _schedulePrebufferNextEpisodes(int gen) {
    final count = settings.prebufferEpisodes.clamp(0, 3);
    if (count <= 0 || core == null || activeDetail == null || activeDetail!.pluginId == 'local') {
      return;
    }
    final detail = activeDetail!;
    final lineIdx = activeLineIndex;
    final curEp = activeEpisodeIndex;
    final line = detail.lines.elementAtOrNull(lineIdx);
    if (line == null || line.episodes.length <= 1) return;

    unawaited(() async {
      // Short grace delay so current episode gets full bandwidth for its first second
      await Future<void>.delayed(const Duration(milliseconds: 900));
      for (int delta = 1; delta <= count; delta++) {
        if (_disposed || gen != _playGen || activeDetail?.sid != detail.sid) return;
        final nextIdx = curEp + delta;
        if (nextIdx >= line.episodes.length) break;
        final key = '${detail.sid}:$lineIdx:$nextIdx';
        PlayResult? playRes;
        final existing = _episodePlayCache[key];
        if (existing != null && DateTime.now().difference(existing.fetchedAt).inMinutes < 8) {
          playRes = existing.result;
        } else {
          try {
            final ep = line.episodes[nextIdx];
            final resJson = await core!.invoke('plugin.play', {
              'pluginId': detail.pluginId,
              'id': detail.id,
              'episodeId': ep.id,
              'line': line.name,
            }) as Map<String, dynamic>;
            if (_disposed || gen != _playGen || activeDetail?.sid != detail.sid) return;
            final parsed = PlayResult.fromJson(resJson);
            if (parsed.streams.isNotEmpty) {
              _episodePlayCache[key] = _CachedEpisodePlay(parsed, DateTime.now());
              prebufferedEpisodeKeys.add(key);
              playRes = parsed;
              notifyListeners();
            }
          } catch (_) {
            continue;
          }
        }
        final firstUrl = playRes?.streams.firstOrNull?.playableUrl;
        if (firstUrl != null && firstUrl.isNotEmpty) {
          try {
            await core!.invoke('proxy.prefetch', {'url': firstUrl});
          } catch (_) {}
        }
      }
    }());
  }

  Future<void> selectStream(int index) async {
    final streams = activePlayResult?.streams ?? const [];
    if (index < 0 || index >= streams.length) return;
    final gen = ++_playGen;
    _blackScreenWatchdog?.cancel();
    _openingVideo = true;
    videoFirstFrameReady = false;
    playerBuffering = true;
    playerError = null;
    activeStreamIndex = index;
    final s = streams[index];
    _activeStreamUrl = s.playableUrl;
    _activeStreamHeaders = s.headers;
    notifyListeners();
    try {
      await videoPlayer.stop();
      await videoPlayer.open(_buildVideoMedia(s.playableUrl, s.headers));
      if (_disposed || gen != _playGen) return;
      await videoPlayer.setRate(playbackSpeed);
      _openingVideo = false;
      _checkMarkFirstFrameReady();
      _armBlackScreenWatchdog(gen);
    } catch (e) {
      _openingVideo = false;
      playerBuffering = false;
      playerError = '切换清晰度失败：$e';
    }
    notifyListeners();
  }

  Future<void> playLocalFile(String path) async {
    if (floatingVideoActive) {
      await closeFloatingVideo();
    }
    if (activeTab != NavTab.player) _returnTab = activeTab;
    musicNowPlayingOpen = false;
    await _resetVideoStageForNewPlayback(clearPlayCache: true);
    final gen = _playGen;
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
    _openingVideo = false;
    _checkMarkFirstFrameReady();
    _armBlackScreenWatchdog(gen);
    showToast('正在播放本地文件');
    notifyListeners();
  }

  Future<void> playDirectBlockVideo(MediaDetail detail, DetailBlock block) async {
    final playUrl = block.playableUrl;
    if (playUrl.isEmpty) {
      showToast('视频地址无效');
      return;
    }
    if (floatingVideoActive) {
      await closeFloatingVideo();
    }
    if (activeTab != NavTab.player) _returnTab = activeTab;
    musicNowPlayingOpen = false;
    await _resetVideoStageForNewPlayback(clearPlayCache: true);
    final gen = _playGen;
    final clipTitle = (block.caption != null && block.caption!.isNotEmpty) ? block.caption! : detail.title;
    verticalDramaMode = false;
    activeLiveChannelTitle = null;
    activeDetail = MediaDetail(
      id: '${detail.id}#block',
      pluginId: detail.pluginId,
      title: clipTitle,
      cover: (block.poster != null && block.poster!.isNotEmpty) ? block.poster! : detail.cover,
      desc: detail.desc,
      tags: detail.tags,
      actors: const [],
      lines: [PlayLine(name: '正文视频', episodes: [EpisodeItem(id: playUrl, name: clipTitle)])],
      chapters: const [],
    );
    activeLineIndex = 0;
    activeEpisodeIndex = 0;
    activePlayResult = PlayResult(
      streams: [
        StreamItem(
          name: (block.format ?? 'mp4').toUpperCase(),
          url: block.url ?? playUrl,
          proxiedUrl: block.proxiedUrl,
          format: block.format ?? 'mp4',
          headers: block.headers,
        ),
      ],
      danmaku: const [],
    );
    activeStreamIndex = 0;
    inspectingDetail = null;
    inspectingActor = null;
    activeTab = NavTab.player;
    _activeStreamUrl = playUrl;
    _activeStreamHeaders = block.headers;
    _interruptMusicForVideo();
    notifyListeners();
    try {
      await _configureMpvProperties(useHardware: settings.hardwareDecode);
      await videoPlayer.open(_buildVideoMedia(playUrl, block.headers));
      if (_disposed || gen != _playGen) return;
      await videoPlayer.setRate(playbackSpeed);
      _openingVideo = false;
      _checkMarkFirstFrameReady();
      _armBlackScreenWatchdog(gen);
    } catch (e) {
      if (gen == _playGen) {
        playerError = e.toString();
        _openingVideo = false;
      }
    }
    notifyListeners();
  }

  Future<void> playLiveChannel(TvChannel ch) async {
    if (floatingVideoActive) {
      await closeFloatingVideo();
    }
    musicNowPlayingOpen = false;
    await _resetVideoStageForNewPlayback(clearPlayCache: true);
    final gen = _playGen;
    activeDetail = null;
    activePlayResult = null;
    activeLiveChannelTitle = ch.name;
    _activeStreamUrl = ch.url;
    _activeStreamHeaders = const {};
    _interruptMusicForVideo();
    await videoPlayer.open(Media(ch.url));
    if (_disposed || gen != _playGen) return;
    await videoPlayer.setRate(1.0);
    _openingVideo = false;
    _checkMarkFirstFrameReady();
    _armBlackScreenWatchdog(gen);
    notifyListeners();
  }

  Future<void> setPlaybackSpeed(double speed, {bool persistDefault = true}) async {
    playbackSpeed = speed;
    if (!isPlayingLive) {
      await videoPlayer.setRate(speed);
    }
    if (persistDefault && (settings.defaultPlaybackSpeed - speed).abs() > 0.01) {
      await updateSettings(settings.copyWith(defaultPlaybackSpeed: speed));
    } else {
      notifyListeners();
    }
  }

  Future<void> setVideoVolume(double v, {bool persist = false}) async {
    final clamped = v.clamp(0.0, 1.0).toDouble();
    videoVolume = clamped;
    videoMuted = clamped <= 0.001;
    unawaited(videoPlayer.setVolume(effectiveVideoVolume * 100.0).catchError((_) {}));
    if (persist && (settings.videoVolume - clamped).abs() > 0.005) {
      await updateSettings(settings.copyWith(videoVolume: clamped));
    } else {
      notifyListeners();
    }
  }

  Future<void> stepVideoVolume(double delta) async {
    final base = videoMuted ? 0.0 : videoVolume;
    final snapped = ((base + delta) * 20).round() / 20.0;
    await setVideoVolume(snapped.clamp(0.0, 1.0).toDouble(), persist: true);
  }

  Future<void> toggleVideoMute() async {
    if (videoMuted || videoVolume <= 0.001) {
      videoMuted = false;
      if (videoVolume <= 0.01) {
        videoVolume = 0.5;
      }
    } else {
      videoMuted = true;
    }
    unawaited(videoPlayer.setVolume(effectiveVideoVolume * 100.0).catchError((_) {}));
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

  void setComicRtl(bool rtl) {
    comicRtl = rtl;
    notifyListeners();
  }

  void setComicImmersive(bool on) {
    if (comicImmersive == on) return;
    comicImmersive = on;
    notifyListeners();
  }

  void closeComic() {
    comicImmersive = false;
    activeTab = _returnTab == NavTab.comic ? NavTab.home : _returnTab;
    notifyListeners();
  }

  void setTvImmersive(bool on) {
    if (tvImmersive == on) return;
    tvImmersive = on;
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
      final vol = effectiveVideoVolume * 100.0;
      await videoPlayer.pause();
      if (windowFullScreen) {
        await togglePlayerFullScreen(false);
      }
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
        'positionMs': isPlayingLive ? 0 : posMs,
        'rate': effectiveVideoRate,
        'volume': vol,
        'isVertical': verticalDramaMode,
        'isLive': isPlayingLive,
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
        if (windowFullScreen) {
          await windowManager.setFullScreen(false);
          windowFullScreen = false;
        }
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

  Future<void> openComic(MediaItem item, {bool forceRefresh = false}) async {
    if (core == null) return;
    if (activeTab != NavTab.comic) _returnTab = activeTab;
    inspectingDetail = null;
    comicImmersive = false;
    activeTab = NavTab.comic;
    // Reuse already-loaded comic instantly when clicking back into the same book
    if (!forceRefresh &&
        activeComic != null &&
        activeComic!.id == item.id &&
        activeComic!.pluginId == item.pluginId &&
        comicImages.isNotEmpty) {
      notifyListeners();
      return;
    }
    final gen = ++_comicGen;
    final incomingSid = '${item.pluginId}:${item.id}';
    if (activeComic?.sid != incomingSid) {
      _prefetchedComicImageUrls.clear();
    }
    activeComic = MediaDetail(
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
    activeComicChapterIndex = 0;
    comicImages = [];
    comicError = null;
    loadingComic = true;
    notifyListeners();
    try {
      final detailJson = await core!.invoke('plugin.detail', {
        'pluginId': item.pluginId,
        'id': item.id,
      }) as Map<String, dynamic>;
      if (gen != _comicGen) return;
      final loaded = MediaDetail.fromJson(detailJson);
      activeComic = loaded.title.isEmpty
          ? MediaDetail(
              id: loaded.id,
              pluginId: loaded.pluginId,
              title: item.title,
              cover: loaded.cover.isNotEmpty ? loaded.cover : item.cover,
              desc: loaded.desc,
              author: loaded.author,
              tags: loaded.tags.isNotEmpty ? loaded.tags : item.tags,
              actors: loaded.actors,
              lines: loaded.lines,
              chapters: loaded.chapters,
            )
          : loaded;
      activeComicChapterIndex = 0;
      if (activeComic!.chapters.isNotEmpty) {
        await loadComicChapter(0, forceRefresh: forceRefresh, generation: gen);
      } else {
        comicError = '该漫画暂无可读章节';
      }
    } catch (e) {
      if (gen != _comicGen) return;
      comicError = '打开漫画失败：$e';
      showToast(comicError!);
    } finally {
      if (gen == _comicGen) {
        loadingComic = false;
        notifyListeners();
      }
    }
  }

  bool isComicChapterCached(int idx) {
    final comic = activeComic;
    if (comic == null || idx < 0 || idx >= comic.chapters.length) return false;
    return _comicChapterCache.containsKey('${comic.sid}:${comic.chapters[idx].id}');
  }

  void prefetchComicImages(List<String> urls) {
    if (core == null || urls.isEmpty) return;
    final fresh = <String>[];
    for (final raw in urls) {
      final u = raw.trim();
      if (u.isEmpty || _prefetchedComicImageUrls.contains(u)) continue;
      if (_prefetchedComicImageUrls.length > 512) {
        _prefetchedComicImageUrls.clear();
      }
      _prefetchedComicImageUrls.add(u);
      fresh.add(u);
    }
    if (fresh.isEmpty) return;
    unawaited(
      core!.invoke('proxy.prefetch_images', {'urls': fresh}).catchError((_) => null),
    );
  }

  Future<void> prefetchNextComicChapter({int lookaheadPages = 6}) async {
    final comic = activeComic;
    if (core == null || comic == null) return;
    final nextIdx = activeComicChapterIndex + 1;
    if (nextIdx >= comic.chapters.length) return;
    final nextChapterId = comic.chapters[nextIdx].id;
    final cacheKey = '${comic.sid}:$nextChapterId';
    final cached = _comicChapterCache[cacheKey];
    if (cached != null) {
      if (cached.isNotEmpty) {
        prefetchComicImages(
          cached.take(lookaheadPages).map((e) => e.displayUrl).toList(),
        );
      }
      return;
    }
    if (!_prefetchingComicChapters.add(cacheKey)) return;
    try {
      final res = await core!.invoke('plugin.pages', {
        'pluginId': comic.pluginId,
        'id': comic.id,
        'mangaId': comic.id,
        'chapterId': nextChapterId,
      }) as Map<String, dynamic>;
      final imgs = ((res['images'] as List?) ?? const [])
          .map((e) => ComicImageItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      if (imgs.isNotEmpty) {
        if (_comicChapterCache.length > 24) {
          _comicChapterCache.remove(_comicChapterCache.keys.first);
        }
        _comicChapterCache[cacheKey] = imgs;
        prefetchComicImages(
          imgs.take(lookaheadPages).map((e) => e.displayUrl).toList(),
        );
      }
    } catch (_) {
      // Silent background prefetch failure — foreground load will retry normally.
    } finally {
      _prefetchingComicChapters.remove(cacheKey);
    }
  }

  Future<void> loadComicChapter(int idx, {bool forceRefresh = false, int? generation}) async {
    if (core == null || activeComic == null) return;
    if (idx < 0 || idx >= activeComic!.chapters.length) return;
    final gen = generation ?? ++_comicGen;
    activeComicChapterIndex = idx;
    final chapterId = activeComic!.chapters[idx].id;
    final cacheKey = '${activeComic!.sid}:$chapterId';
    if (!forceRefresh && _comicChapterCache.containsKey(cacheKey)) {
      comicImages = _comicChapterCache[cacheKey]!;
      comicError = null;
      loadingComic = false;
      notifyListeners();
      if (comicImages.isNotEmpty) {
        prefetchComicImages(comicImages.take(8).map((e) => e.displayUrl).toList());
        if (comicImages.length <= 6) {
          unawaited(prefetchNextComicChapter());
        }
      }
      return;
    }
    comicImages = [];
    comicError = null;
    loadingComic = true;
    notifyListeners();
    try {
      final res = await core!.invoke('plugin.pages', {
        'pluginId': activeComic!.pluginId,
        'id': activeComic!.id,
        'mangaId': activeComic!.id,
        'chapterId': chapterId,
      }) as Map<String, dynamic>;
      if (gen != _comicGen) return;
      final imgs = ((res['images'] as List?) ?? const [])
          .map((e) => ComicImageItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      comicImages = imgs;
      if (imgs.isNotEmpty) {
        if (_comicChapterCache.length > 24) {
          _comicChapterCache.remove(_comicChapterCache.keys.first);
        }
        _comicChapterCache[cacheKey] = imgs;
        prefetchComicImages(imgs.take(8).map((e) => e.displayUrl).toList());
        if (imgs.length <= 6) {
          unawaited(prefetchNextComicChapter());
        }
      } else {
        comicError = '当前章节未返回图片';
      }
    } catch (e) {
      if (gen != _comicGen) return;
      comicError = '加载章节失败：$e';
      showToast(comicError!);
    } finally {
      if (gen == _comicGen) {
        loadingComic = false;
        notifyListeners();
      }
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
    final q = query.trim();
    if (core == null || q.isEmpty) return;
    musicSearchQuery = q;
    searchingMusic = true;
    notifyListeners();
    try {
      final res = await core!.invoke('music.search', {
        'query': q,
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

      // Backfill missing cover / album from resolve payload or cached hub playlists
      final resolvedCover = (res['cover'] ?? '').toString();
      final resolvedAlbum = (res['album'] ?? '').toString();
      String finalCover = track.cover.isNotEmpty ? track.cover : resolvedCover;
      if (finalCover.isEmpty) {
        finalCover = _findFallbackCoverForTrack(track);
      }
      final finalAlbum = track.album.isNotEmpty ? track.album : resolvedAlbum;
      if (finalCover != track.cover || finalAlbum != track.album) {
        final enriched = track.copyWith(cover: finalCover, album: finalAlbum);
        currentTrack = enriched;
        if (musicQueueIndex >= 0 && musicQueueIndex < musicQueue.length && musicQueue[musicQueueIndex].uid == track.uid) {
          musicQueue[musicQueueIndex] = enriched;
        }
      }

      await videoPlayer.pause();
      await _applyMusicEqPreset(settings.musicEqPreset);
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

  String _findFallbackCoverForTrack(MusicTrack target) {
    for (final list in [
      musicFavorites,
      musicResults,
      musicDailyTracks,
      musicFmTracks,
      ...musicCharts.map((c) => c.tracks),
      ...musicPlaylists.map((p) => p.tracks),
      ...musicCloudPlaylists.map((p) => p.tracks),
    ]) {
      for (final t in list) {
        if ((t.uid == target.uid || (t.title == target.title && t.artist == target.artist)) &&
            t.cover.isNotEmpty) {
          return t.cover;
        }
      }
    }
    return '';
  }

  Future<void> setMusicEqPreset(String preset) async {
    await updateSettings(settings.copyWith(musicEqPreset: preset));
    final label = switch (preset) {
      'bass' => '重低音 Bass',
      'pop' => '流行人声 Pop',
      'rock' => '摇滚现场 Rock',
      'jazz' => '爵士暖调 Jazz',
      'surround' => '3D 环绕空间',
      'vocal' => '清澈人声 Vocal',
      _ => '原声纯净',
    };
    showToast('已切换音效：$label');
  }

  Future<void> cycleMusicPlayMode() async {
    final next = switch (settings.musicPlayMode) {
      'loop' => 'single',
      'single' => 'shuffle',
      _ => 'loop',
    };
    await updateSettings(settings.copyWith(musicPlayMode: next));
    final label = switch (next) {
      'single' => '单曲循环',
      'shuffle' => '随机播放',
      _ => '列表循环',
    };
    showToast('播放模式：$label');
  }

  void removeFromMusicQueue(int index) {
    if (index < 0 || index >= musicQueue.length) return;
    final removingCurrent = index == musicQueueIndex;
    musicQueue.removeAt(index);
    if (musicQueue.isEmpty) {
      musicQueueIndex = -1;
      currentTrack = null;
      musicPlayer.stop();
    } else if (removingCurrent) {
      final nextIdx = index.clamp(0, musicQueue.length - 1);
      playMusicTrack(musicQueue[nextIdx]);
    } else if (index < musicQueueIndex) {
      musicQueueIndex--;
    }
    notifyListeners();
  }

  void reorderMusicQueue(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= musicQueue.length) return;
    if (newIndex < 0 || newIndex >= musicQueue.length) return;
    if (oldIndex == newIndex) return;
    final activeUid = currentTrack?.uid;
    final moved = musicQueue.removeAt(oldIndex);
    musicQueue.insert(newIndex, moved);
    if (activeUid != null) {
      musicQueueIndex = musicQueue.indexWhere((t) => t.uid == activeUid);
    }
    notifyListeners();
  }

  void clearMusicQueue() {
    musicQueue.clear();
    musicQueueIndex = -1;
    currentTrack = null;
    musicNowPlayingOpen = false;
    musicPlayer.stop();
    notifyListeners();
  }

  void playTrackNextInQueue(MusicTrack track) {
    final existingIdx = musicQueue.indexWhere((t) => t.uid == track.uid);
    if (existingIdx == musicQueueIndex) return;
    if (existingIdx >= 0) {
      musicQueue.removeAt(existingIdx);
      if (existingIdx < musicQueueIndex) musicQueueIndex--;
    }
    final insertAt = (musicQueueIndex + 1).clamp(0, musicQueue.length);
    musicQueue.insert(insertAt, track);
    notifyListeners();
    showToast('已将「${track.title}」设为下一首播放');
  }

  void setMusicVolume(double v) {
    final clamped = v.clamp(0.0, 1.0);
    musicVolume = clamped;
    if (clamped > 0 && musicMuted) {
      musicMuted = false;
    }
    musicPlayer.setVolume(musicMuted ? 0.0 : clamped * 100.0);
    notifyListeners();
  }

  void toggleMusicMute() {
    musicMuted = !musicMuted;
    musicPlayer.setVolume(musicMuted ? 0.0 : musicVolume * 100.0);
    notifyListeners();
  }

  void jumpToMusicSearch(String keyword) {
    final q = keyword.trim();
    if (q.isEmpty) return;
    musicSearchQuery = q;
    musicSearchTrigger++;
    musicNowPlayingOpen = false;
    activeTab = NavTab.music;
    musicSubTab = 0;
    notifyListeners();
    unawaited(searchMusic(q));
  }

  Future<void> playNextMusic() async {
    if (musicQueue.isEmpty) return;
    int nextIdx;
    if (settings.musicPlayMode == 'shuffle' && musicQueue.length > 1) {
      final rng = math.Random();
      do {
        nextIdx = rng.nextInt(musicQueue.length);
      } while (nextIdx == musicQueueIndex);
    } else {
      nextIdx = (musicQueueIndex + 1) % musicQueue.length;
    }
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
    await addPersonalNas(
      kind: 'navidrome',
      name: name,
      serverUrl: serverUrl,
      username: username,
      password: password,
    );
  }

  Future<bool> addPersonalNas({
    required String kind,
    required String name,
    required String serverUrl,
    required String username,
    required String password,
  }) async {
    if (core == null) return false;
    final kindLabel = switch (kind) {
      'emby' => 'Emby',
      'jellyfin' => 'Jellyfin',
      'fnos' => '飞牛音乐 fnOS',
      _ => 'Navidrome',
    };
    try {
      await core!.invoke('music.add_nas', {
        'name': name.trim().isEmpty ? kindLabel : name.trim(),
        'config': {
          'kind': kind,
          'serverUrl': serverUrl.trim(),
          'username': username.trim(),
          'password': password,
        },
      });
      await refreshSnapshot();
      musicHubLoaded = false;
      showToast('已添加 $kindLabel 个人曲库');
      return true;
    } catch (e) {
      showToast('添加 NAS 失败：$e');
      return false;
    }
  }

  Future<Map<String, dynamic>?> testPersonalNas({
    required String kind,
    required String serverUrl,
    required String username,
    required String password,
  }) async {
    if (core == null) return null;
    try {
      final res = await core!.invoke('music.test_nas', {
        'config': {
          'kind': kind,
          'serverUrl': serverUrl.trim(),
          'username': username.trim(),
          'password': password,
        },
      }) as Map<String, dynamic>;
      return res;
    } catch (e) {
      showToast('连接测试失败：$e');
      return null;
    }
  }

  Future<List<MusicTrack>> fetchNasTracks(String sourceId) async {
    if (core == null) return const [];
    try {
      final res = await core!.invoke('music.nas_tracks', {'id': sourceId}) as Map<String, dynamic>;
      return ((res['tracks'] as List?) ?? const [])
          .map((e) => MusicTrack.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      showToast('拉取 NAS 曲库失败：$e');
      return const [];
    }
  }

  Future<bool> importMusicScript(String script, {String protocol = 'auto'}) async {
    if (core == null || script.trim().isEmpty) return false;
    final proto = protocol == 'auto'
        ? ((script.contains('globalThis.lx') || script.contains('lx.on')) ? 'lx' : 'musicfree')
        : protocol;
    try {
      await core!.invoke('music.import_script', {'script': script, 'protocol': proto});
      await refreshSnapshot();
      musicHubLoaded = false;
      showToast('已导入 ${proto == "lx" ? "洛雪" : "MusicFree"} 音乐脚本');
      return true;
    } catch (e) {
      showToast('导入脚本失败：$e');
      return false;
    }
  }

  // ==================== Generic Plugin QR & Cookie Login ====================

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

  Future<Map<String, dynamic>> importPluginCookies(
    String pluginId, {
    String url = '',
    required String cookies,
  }) async {
    if (core == null) throw const RpcException('E_INTERNAL', '核心引擎未就绪');
    final res = await core!.invoke('plugin.import_cookies', {
      'pluginId': pluginId,
      'url': url,
      'cookies': cookies,
    }) as Map<String, dynamic>;
    await refreshSnapshot();
    if (res['loggedIn'] == true) {
      musicHubLoaded = false;
      unawaited(syncAccount(pluginId));
    }
    return res;
  }

  Future<void> refreshAccountProfile(String pluginId) async {
    if (core == null) return;
    try {
      await core!.invoke('plugin.account_profile', {'pluginId': pluginId});
      await refreshSnapshot();
    } catch (e) {
      showToast('刷新账号资料失败：$e');
    }
  }

  Future<void> syncAccount(String pluginId) async {
    if (core == null) return;
    try {
      final res = await core!.invoke('plugin.account_sync', {'pluginId': pluginId}) as Map<String, dynamic>;
      await refreshSnapshot();
      if (plugins.any((p) => p.id == pluginId && p.type == 'music')) {
        musicHubLoaded = false;
        unawaited(ensureMusicHubLoaded(force: true));
      }
      final note = (res['note'] ?? '').toString();
      showToast(note.isNotEmpty
          ? note
          : '云端同步完成：历史 ${res['historySynced'] ?? 0} 条 · 收藏 ${res['favoritesSynced'] ?? 0} 条');
    } catch (e) {
      showToast('账号同步失败：$e');
    }
  }

  Future<void> logoutAccount(String pluginId) async {
    if (core == null) return;
    try {
      await core!.invoke('plugin.account_logout', {'pluginId': pluginId});
      await refreshSnapshot();
      if (plugins.any((p) => p.id == pluginId && p.type == 'music')) {
        musicHubLoaded = false;
        musicCloudPlaylists = [];
      }
      showToast('已退出账号');
    } catch (e) {
      showToast('退出账号失败：$e');
    }
  }

  // ==================== Plugins, Subscriptions, Search & Library ====================

  Future<bool> _runImportTask(String initialStatus, Future<void> Function() task) async {
    if (importingSource) {
      showToast('正在导入其他片源，请稍候…');
      return false;
    }
    importingSource = true;
    importingStatusText = initialStatus;
    importingElapsedSec = 0;
    _importTimer?.cancel();
    _importTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || !importingSource) return;
      importingElapsedSec++;
      notifyListeners();
    });
    notifyListeners();
    try {
      await task();
      return true;
    } finally {
      _importTimer?.cancel();
      importingSource = false;
      importingStatusText = '';
      importingElapsedSec = 0;
      notifyListeners();
    }
  }

  Future<bool> importUrlSmart(String rawUrl) async {
    final url = rawUrl.trim();
    if (url.isEmpty || core == null) return false;
    bool ok = false;
    await _runImportTask('正在连接并解析订阅地址…', () async {
      try {
        if (url.toLowerCase().endsWith('.m3u') || url.toLowerCase().endsWith('.m3u8')) {
          importingStatusText = '正在拉取 M3U 直播列表…';
          notifyListeners();
          await core!.invoke('tvbox.import_m3u', {'url': url, 'name': '订阅直播源'});
          showToast('已导入 M3U 直播列表');
        } else if (url.toLowerCase().endsWith('.js') || url.contains('plugins.json')) {
          importingStatusText = '正在下载并校验音乐音源脚本…';
          notifyListeners();
          await core!.invoke('music.import_url', {'url': url});
          showToast('已导入音乐插件源');
        } else {
          importingStatusText = '正在拉取插件订阅与脚本包…';
          notifyListeners();
          final res = await core!.invoke('plugin.install_url', {'url': url}) as Map<String, dynamic>;
          final cnt = (res['installed'] as List?)?.length ?? 0;
          showToast('已安装 $cnt 个插件');
        }
        importingStatusText = '正在刷新片库快照…';
        notifyListeners();
        invalidateDiscoverCaches();
        await refreshSnapshot();
        await refreshLogs();
        if (activeSourceId == null && videoSources.isNotEmpty) {
          await selectHomeSource(videoSources.first.$1);
        }
        ok = true;
      } catch (e) {
        showToast('导入失败：$e');
      }
    });
    return ok;
  }

  Future<void> refreshSubscription(String url) async {
    if (core == null || url.trim().isEmpty) return;
    await _runImportTask('正在刷新订阅源…', () async {
      try {
        final res = await core!.invoke('plugin.install_url', {'url': url.trim()}) as Map<String, dynamic>;
        invalidateDiscoverCaches();
        await refreshSnapshot();
        await refreshLogs();
        final cnt = (res['installed'] as List?)?.length ?? 0;
        showToast('订阅已刷新，已同步 $cnt 个插件');
      } catch (e) {
        showToast('刷新订阅失败：$e');
      }
    });
  }

  Future<void> removeSubscription(String url) async {
    if (core == null) return;
    try {
      await core!.invoke('plugin.remove_subscription', {'url': url});
      await refreshSnapshot();
      showToast('已移除订阅记录');
    } catch (e) {
      showToast('移除订阅失败：$e');
    }
  }

  Future<void> refreshAllSubscriptions() async {
    if (core == null) return;
    await _runImportTask('正在刷新订阅并检查插件更新…', () async {
      try {
        final res = await core!.invoke('plugin.refresh_subscriptions') as Map<String, dynamic>;
        invalidateDiscoverCaches();
        await refreshSnapshot();
        await refreshLogs();
        showToast('订阅已刷新，已更新 ${res['refreshed'] ?? 0} 个插件');
        if (activeSourceId != null) {
          await selectHomeSource(activeSourceId!);
        }
      } catch (e) {
        showToast('刷新订阅失败：$e');
      }
    });
  }

  String _formatBackupSummary(dynamic res) {
    if (res is! Map) return '备份导入完成';
    final parts = <String>[];
    final p = (res['plugins'] as num?)?.toInt() ?? 0;
    final sub = (res['subscriptions'] as num?)?.toInt() ?? 0;
    final h = (res['history'] as num?)?.toInt() ?? 0;
    final f = (res['favorites'] as num?)?.toInt() ?? 0;
    final c = (res['cmsSites'] as num?)?.toInt() ?? 0;
    final m = (res['musicPlugins'] as num?)?.toInt() ?? 0;
    if (p > 0) parts.add('插件 $p 个');
    if (sub > 0) parts.add('订阅 $sub 个');
    if (h > 0) parts.add('历史 $h 条');
    if (f > 0) parts.add('收藏 $f 部');
    if (c > 0) parts.add('采集站 $c 个');
    if (m > 0) parts.add('音乐/NAS $m 个');
    return parts.isEmpty ? '已恢复备份配置与偏好' : '备份恢复成功：${parts.join(" · ")}';
  }

  Future<bool> _looksLikeBackupFile(String filePath) async {
    try {
      final f = File(filePath);
      final raf = await f.open();
      try {
        final head = await raf.read(256);
        if (head.length >= 5 &&
            head[0] == 0x49 &&
            head[1] == 0x44 &&
            head[2] == 0x4A &&
            head[3] == 0x42 &&
            head[4] == 0x01) {
          return true;
        }
        final headText = String.fromCharCodes(head.where((b) => b >= 9 && b < 127));
        return headText.contains('idjbackup-v1');
      } finally {
        await raf.close();
      }
    } catch (_) {
      return false;
    }
  }

  Future<void> handleDroppedFile(String filePath) async {
    if (core == null) return;
    final lower = filePath.toLowerCase();
    if (lower.endsWith('.mp4') ||
        lower.endsWith('.mkv') ||
        lower.endsWith('.mov') ||
        lower.endsWith('.ts') ||
        lower.endsWith('.flv')) {
      await playLocalFile(filePath);
      return;
    }
    final isBackup = lower.endsWith('.idjbackup') || await _looksLikeBackupFile(filePath);
    final fileName = filePath.split(Platform.pathSeparator).last;
    await _runImportTask('正在导入本地文件 $fileName…', () async {
      try {
        if (isBackup) {
          final res = await core!.invoke('backup.import_file', {'path': filePath});
          invalidateDiscoverCaches();
          musicHubLoaded = false;
          await refreshSnapshot();
          await refreshLogs();
          if (activeSourceId == null && videoSources.isNotEmpty) {
            await selectHomeSource(videoSources.first.$1);
          }
          showToast(_formatBackupSummary(res));
        } else if (lower.endsWith('.idjplugin')) {
          await core!.invoke('plugin.install_file', {'path': filePath});
          invalidateDiscoverCaches();
          await refreshSnapshot();
          await refreshLogs();
          showToast('已安装插件包');
          if (activeSourceId == null && videoSources.isNotEmpty) {
            await selectHomeSource(videoSources.first.$1);
          }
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
            'name': fileName,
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
            invalidateDiscoverCaches();
            await refreshSnapshot();
            if (activeSourceId == null && videoSources.isNotEmpty) {
              await selectHomeSource(videoSources.first.$1);
            }
            showToast('已安装插件 JSON');
          }
        } else {
          showToast('不支持的文件类型：$fileName');
        }
      } catch (e) {
        showToast('处理文件失败：$e');
      }
    });
  }

  Future<bool> installPluginText(String text) async {
    if (core == null || text.trim().isEmpty) return false;
    bool ok = false;
    await _runImportTask('正在解析并安装粘贴内容…', () async {
      try {
        final trimmed = text.trim();
        if (trimmed.contains('#EXTM3U')) {
          await core!.invoke('tvbox.import_m3u', {'content': trimmed, 'name': '粘贴直播列表'});
          showToast('已导入 M3U 直播列表');
        } else if (trimmed.contains('"sites"') && !trimmed.contains('"manifest"')) {
          await core!.invoke('tvbox.import_json', {'content': trimmed});
          showToast('已导入 TVBox 配置');
        } else {
          await core!.invoke('plugin.install_text', {'text': trimmed, 'originUrl': 'paste'});
          showToast('已安装插件');
        }
        invalidateDiscoverCaches();
        musicHubLoaded = false;
        await refreshSnapshot();
        await refreshLogs();
        if (activeSourceId == null && videoSources.isNotEmpty) {
          await selectHomeSource(videoSources.first.$1);
        }
        ok = true;
      } catch (e) {
        showToast('解析失败：$e');
      }
    });
    return ok;
  }

  Future<bool> importLiveText(String content, {String name = ''}) async {
    if (core == null || content.trim().isEmpty) return false;
    try {
      final trimmed = content.trim();
      if (trimmed.startsWith('{') && trimmed.contains('"sites"')) {
        await core!.invoke('tvbox.import_json', {'content': trimmed});
        showToast('已导入 TVBox 配置');
      } else {
        await core!.invoke('tvbox.import_m3u', {
          'content': trimmed,
          'name': name.trim().isEmpty ? '自定义直播列表' : name.trim(),
        });
        showToast('已导入直播源');
      }
      await refreshSnapshot();
      return true;
    } catch (e) {
      showToast('导入直播源失败：$e');
      return false;
    }
  }

  Future<void> removeLiveSource(String id) async {
    if (core == null) return;
    try {
      await core!.invoke('tvbox.remove_live', {'id': id});
      await refreshSnapshot();
      showToast('已移除直播源');
    } catch (e) {
      showToast('移除失败：$e');
    }
  }

  Future<bool> addMacCmsSite({required String name, required String api, bool adult = false}) async {
    if (core == null) return false;
    try {
      await core!.invoke('maccms.add', {
        'name': name.trim(),
        'api': api.trim(),
        'adult': adult,
      });
      if (!settings.enableMaccms) {
        await updateSettings(settings.copyWith(enableMaccms: true));
      }
      await refreshSnapshot();
      showToast('已添加采集站');
      return true;
    } catch (e) {
      showToast('添加采集站失败：$e');
      return false;
    }
  }

  Future<void> toggleMacCmsSite(String key, bool enabled) async {
    if (core == null) return;
    await core!.invoke('maccms.toggle', {'key': key, 'enabled': enabled});
    await refreshSnapshot();
  }

  Future<void> removeMacCmsSite(String key) async {
    if (core == null) return;
    await core!.invoke('maccms.remove', {'key': key});
    await refreshSnapshot();
    showToast('已移除采集站');
  }

  Future<void> updatePluginSettings(String id, Map<String, String> values) async {
    if (core == null) return;
    try {
      await core!.invoke('plugin.update_settings', {'id': id, 'settings': values});
      invalidateDiscoverCaches();
      await refreshSnapshot();
      showToast('插件参数已保存');
    } catch (e) {
      showToast('保存参数失败：$e');
    }
  }

  static String? suggestedWildcardDomain(String rawHost) {
    const multiTenant = {
      'github.io', 'githubusercontent.com', 'pages.dev', 'workers.dev',
      'vercel.app', 'netlify.app', 'fly.dev', 'onrender.com',
      'web.app', 'firebaseapp.com', 'jsdelivr.net', 'cloudfront.net',
      'azurewebsites.net', 'herokuapp.com',
    };
    const twoPartTlds = {
      'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'edu.cn',
      'co.jp', 'ne.jp', 'or.jp', 'co.kr', 'or.kr',
      'co.uk', 'org.uk', 'com.hk', 'com.tw', 'org.tw', 'idv.tw',
      'com.au', 'net.au', 'com.sg', 'com.my',
    };
    final host = rawHost.trim().toLowerCase();
    if (host.isEmpty || host.startsWith('*.') || !host.contains('.')) return null;
    final parts = host.split('.');
    if (parts.length < 2) return null;
    final last2 = '${parts[parts.length - 2]}.${parts[parts.length - 1]}';
    String root;
    if (multiTenant.contains(last2)) {
      if (parts.length < 4) return null;
      root = '${parts[parts.length - 3]}.$last2';
    } else if (twoPartTlds.contains(last2)) {
      if (parts.length < 3) return null;
      root = '${parts[parts.length - 3]}.$last2';
    } else {
      root = last2;
    }
    return '*.$root';
  }

  bool _pluginAlreadyAllowsHost(String pluginId, String host) {
    final p = plugins.where((x) => x.id == pluginId).firstOrNull;
    if (p == null) return false;
    final allRules = <String>[
      ...p.httpDomains,
      ...p.mediaDomains,
      ...p.extraDomains,
    ];
    final h = host.toLowerCase();
    for (final raw in allRules) {
      final r = raw.trim().toLowerCase();
      if (r.startsWith('*.')) {
        final suffix = r.substring(2);
        if (h == suffix || h.endsWith('.$suffix')) return true;
      } else if (h == r) {
        return true;
      }
    }
    return false;
  }

  String _pluginDisplayName(String pluginId) {
    final p = plugins.where((x) => x.id == pluginId).firstOrNull;
    return p?.name ?? pluginId;
  }

  void _clearDomainAuthDenials(String pluginId) {
    final prefix = '$pluginId#';
    _deniedDomainAuthUntil.removeWhere((k, _) => k.startsWith(prefix));
  }

  Future<bool> requestPluginDomainAuth(String pluginId, String rawHost) async {
    if (core == null) return false;
    final host = rawHost.trim().toLowerCase();
    if (host.isEmpty || !host.contains('.')) return false;
    if (_pluginAlreadyAllowsHost(pluginId, host)) return true;

    final key = '$pluginId#$host';
    final deniedUntil = _deniedDomainAuthUntil[key];
    if (deniedUntil != null && deniedUntil.isAfter(DateTime.now())) {
      return false;
    }

    final existing = _inflightDomainAuth[key];
    if (existing != null) {
      return await existing;
    }

    final completer = Completer<bool>();
    _inflightDomainAuth[key] = completer.future;

    final prev = _domainDialogSerial;
    final releaseGate = Completer<void>();
    _domainDialogSerial = releaseGate.future;

    () async {
      try {
        await prev;
        await refreshSnapshot();
        if (_pluginAlreadyAllowsHost(pluginId, host)) {
          completer.complete(true);
          return;
        }
        final untilNow = _deniedDomainAuthUntil[key];
        if (untilNow != null && untilNow.isAfter(DateTime.now())) {
          completer.complete(false);
          return;
        }
        final decisionCompleter = Completer<String?>();
        pendingDomainAuth = PendingDomainAuthRequest(
          pluginId: pluginId,
          pluginName: _pluginDisplayName(pluginId),
          host: host,
          wildcard: suggestedWildcardDomain(host),
          finish: (chosenRule) {
            if (!decisionCompleter.isCompleted) {
              decisionCompleter.complete(chosenRule);
            }
          },
        );
        notifyListeners();

        final chosen = await decisionCompleter.future.timeout(
          const Duration(seconds: 60),
          onTimeout: () => null,
        );
        pendingDomainAuth = null;
        notifyListeners();

        if (chosen != null && chosen.isNotEmpty) {
          await core!.invoke('plugin.add_domain', {'id': pluginId, 'domain': chosen});
          _clearDomainAuthDenials(pluginId);
          invalidateDiscoverCaches();
          await refreshSnapshot();
          showToast('已授权域名：$chosen');
          completer.complete(true);
        } else {
          _deniedDomainAuthUntil[key] = DateTime.now().add(const Duration(seconds: 60));
          completer.complete(false);
        }
      } catch (_) {
        pendingDomainAuth = null;
        notifyListeners();
        if (!completer.isCompleted) completer.complete(false);
      } finally {
        _inflightDomainAuth.remove(key);
        if (!releaseGate.isCompleted) releaseGate.complete();
      }
    }();

    return completer.future;
  }

  void resolvePendingDomainAuth(String? chosenRule) {
    final req = pendingDomainAuth;
    if (req == null) return;
    req.finish(chosenRule);
  }

  Future<bool> addPluginExtraDomain(String id, String domain) async {
    if (core == null || domain.trim().isEmpty) return false;
    try {
      await core!.invoke('plugin.add_domain', {'id': id, 'domain': domain.trim()});
      _clearDomainAuthDenials(id);
      await refreshSnapshot();
      showToast('已授权域名：${domain.trim()}');
      return true;
    } catch (e) {
      showToast('添加域名失败：$e');
      return false;
    }
  }

  Future<void> removePluginExtraDomain(String id, String domain) async {
    if (core == null) return;
    try {
      await core!.invoke('plugin.remove_domain', {'id': id, 'domain': domain});
      _clearDomainAuthDenials(id);
      await refreshSnapshot();
      showToast('已移除域名：$domain');
    } catch (e) {
      showToast('移除域名失败：$e');
    }
  }

  Future<void> togglePlugin(String id, bool enabled) async {
    if (core == null) return;
    await core!.invoke('plugin.toggle', {'id': id, 'enabled': enabled});
    invalidateDiscoverCaches();
    await refreshSnapshot();
  }

  Future<void> togglePluginsBatch(Iterable<String> ids, bool enabled) async {
    if (core == null) return;
    final list = ids.toSet().toList();
    if (list.isEmpty) return;
    int changed = 0;
    for (final id in list) {
      try {
        await core!.invoke('plugin.toggle', {'id': id, 'enabled': enabled});
        changed++;
      } catch (_) {}
    }
    invalidateDiscoverCaches();
    await refreshSnapshot();
    showToast(enabled ? '已批量启用 $changed 个插件' : '已批量停用 $changed 个插件');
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

  Future<void> removePluginsBatch(Iterable<String> ids) async {
    if (core == null) return;
    final list = ids.toSet().toList();
    if (list.isEmpty) return;
    int removed = 0;
    for (final id in list) {
      try {
        await core!.invoke('plugin.remove', {'id': id});
        if (activeSourceId == id) {
          activeSourceId = null;
          homeItems = [];
          homeCategories = [];
        }
        removed++;
      } catch (_) {}
    }
    invalidateDiscoverCaches();
    await refreshSnapshot();
    showToast('已批量卸载 $removed 个插件');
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
    var q = keyword.trim();
    if (core == null || q.isEmpty) return;
    var pid = pluginId ?? searchPluginId;

    // Support `@片源名 关键词` inline syntax
    if (q.startsWith('@') && q.contains(' ')) {
      final sp = q.indexOf(' ');
      final token = q.substring(1, sp).trim().toLowerCase();
      final rest = q.substring(sp + 1).trim();
      if (token.isNotEmpty && rest.isNotEmpty) {
        final matchSrc = allVideoSources.where((s) {
          final disp = displaySourceName(s.$1, s.$2).toLowerCase();
          return disp.contains(token) || s.$2.toLowerCase().contains(token) || s.$1.toLowerCase().contains(token);
        }).firstOrNull;
        if (matchSrc != null) {
          pid = matchSrc.$1;
          q = rest;
        }
      }
    }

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
      if (pid.startsWith('folder:')) {
        final fid = pid.substring('folder:'.length);
        final folder = settings.homeFolders.where((f) => f.id == fid).firstOrNull;
        final memberIds = folder?.sourceKeys ?? const <String>[];
        final merged = <MediaItem>[];
        final seen = searchResults.map((e) => e.sid).toSet();
        var anyMore = false;
        await Future.wait(memberIds.map((mid) async {
          try {
            final r = await core!.invoke('plugin.search', {
              'keyword': q,
              'pluginId': mid,
              'page': page,
            }) as Map<String, dynamic>;
            final list = ((r['items'] as List?) ?? const [])
                .map((e) => MediaItem.fromJson(Map<String, dynamic>.from(e as Map)))
                .toList();
            if (r['hasMore'] == true && list.isNotEmpty) anyMore = true;
            for (final it in list) {
              if (seen.add(it.sid)) merged.add(it);
            }
          } catch (_) {}
        }));
        searchResults = loadMore ? [...searchResults, ...merged] : merged;
        searchHasMore = anyMore && merged.isNotEmpty;
        searchPage = page;
        searchNextCursor = null;
      } else {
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
      }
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
    _blackScreenWatchdog?.cancel();
    _importTimer?.cancel();
    if (floatingVideoActive && Platform.isMacOS) {
      unawaited(_floatingChannel.invokeMethod('close').catchError((_) {}));
    }
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    videoPlayer.dispose();
    musicPlayer.dispose();
    novelAudioPlayer.dispose();
    super.dispose();
  }
}

class _CachedEpisodePlay {
  final PlayResult result;
  final DateTime fetchedAt;
  const _CachedEpisodePlay(this.result, this.fetchedAt);
}
