import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/doodle_kit.dart';
import '../theme/idj_theme.dart';
import '../theme/skeleton_kit.dart';

class TvBoxScreen extends StatefulWidget {
  final AppController ctrl;
  const TvBoxScreen({super.key, required this.ctrl});

  @override
  State<TvBoxScreen> createState() => _TvBoxScreenState();
}

class _TvBoxScreenState extends State<TvBoxScreen> {
  final _urlCtrl = TextEditingController();
  final int _selectedSourceIdx = 0;
  String? _selectedGroup;
  TvChannel? _playingChannel;

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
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

    return Padding(
      padding: const EdgeInsets.fromLTRB(92, 62, 28, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          YMDoodleSectionHeader(
            title: 'TVBox 与直播',
            trailing: SizedBox(
              width: 360,
              child: YMTextField(
                controller: _urlCtrl,
                placeholder: '导入 M3U 直播链接或 TVBox JSON 配置',
                leadingIcon: Icons.live_tv_rounded,
                onSubmitted: (v) async {
                  await ctrl.importUrlSmart(v);
                  _urlCtrl.clear();
                },
              ),
            ),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: liveSrc == null
                ? Center(
                    child: Text(
                      '暂无直播列表，在上方输入 M3U 链接或直接拖入 .m3u / .json 文件',
                      style: TextStyle(color: c.secondary, fontSize: 14),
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
                            SizedBox(
                              height: 32,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: groups.length,
                                separatorBuilder: (_, _) => const SizedBox(width: 6),
                                itemBuilder: (_, i) {
                                  final g = groups[i];
                                  final on = g == activeGroup;
                                  return YMControlSurface(
                                    radius: 999,
                                    focused: on,
                                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                                    onTap: () => setState(() => _selectedGroup = g),
                                    child: Text(g, style: TextStyle(color: on ? c.accent : c.secondary, fontSize: 12)),
                                  );
                                },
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
                      // Right Live Monitor Stage
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(18),
                          child: Container(
                            color: Colors.black,
                            child: _playingChannel == null
                                ? Center(
                                    child: Text('点击左侧频道即刻预览直播', style: TextStyle(color: c.secondary, fontSize: 14)),
                                  )
                                : Video(controller: ctrl.videoController),
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class ComicScreen extends StatelessWidget {
  final AppController ctrl;
  const ComicScreen({super.key, required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final c = context.idj;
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
                '安装漫画类型 .idjplugin 后，在首页点开任意漫画即可在此使用日漫双页跨页或定宽条漫模式阅览。',
                style: TextStyle(color: c.secondary, fontSize: 13.5),
              ),
            ],
          ),
        ),
      );
    }

    final chapter = detail.chapters.elementAtOrNull(ctrl.activeComicChapterIndex);
    return Stack(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(92, 58, 28, 76),
          child: ctrl.loadingComic
              ? YMComicPagesSkeleton(dualPage: ctrl.comicDualPage)
              : ctrl.comicDualPage
                  ? ListView.builder(
                      itemCount: (ctrl.comicImages.length / 2).ceil(),
                      itemBuilder: (_, pairIdx) {
                        final first = ctrl.comicImages[pairIdx * 2];
                        final second = pairIdx * 2 + 1 < ctrl.comicImages.length
                            ? ctrl.comicImages[pairIdx * 2 + 1]
                            : null;
                        final leftImg = ctrl.comicRtl ? second : first;
                        final rightImg = ctrl.comicRtl ? first : second;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 14),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (leftImg != null)
                                Flexible(
                                  child: Image.network(
                                    leftImg.displayUrl,
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                                  ),
                                ),
                              if (leftImg != null && rightImg != null) const SizedBox(width: 4),
                              if (rightImg != null)
                                Flexible(
                                  child: Image.network(
                                    rightImg.displayUrl,
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    )
                  : Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: ListView.builder(
                          itemCount: ctrl.comicImages.length,
                          itemBuilder: (_, i) => Image.network(
                            ctrl.comicImages[i].displayUrl,
                            fit: BoxFit.fitWidth,
                            errorBuilder: (_, _, _) => const SizedBox.shrink(),
                          ),
                        ),
                      ),
                    ),
        ),
        // Single-layer obsidian floating reader bar
        Positioned(
          bottom: 18,
          left: 0,
          right: 0,
          child: Center(
            child: YMDockSurface(
              radius: 999,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  YMControlSurface(
                    radius: 999,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    onTap: () => ctrl.loadComicChapter(ctrl.activeComicChapterIndex - 1),
                    child: Text('上一话', style: TextStyle(color: c.text, fontSize: 12.5)),
                  ),
                  const SizedBox(width: 14),
                  Text(
                    '${detail.title}  ${chapter?.name ?? ""}',
                    style: TextStyle(color: c.text, fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(width: 14),
                  YMSegmentedTabs(
                    labels: const ['双页跨页', '居中条漫'],
                    selectedIndex: ctrl.comicDualPage ? 0 : 1,
                    onChanged: (i) => ctrl.setComicDualPage(i == 0),
                    height: 30,
                  ),
                  const SizedBox(width: 14),
                  YMControlSurface(
                    radius: 999,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    onTap: () => ctrl.loadComicChapter(ctrl.activeComicChapterIndex + 1),
                    child: Text('下一话', style: TextStyle(color: c.accent, fontSize: 12.5, fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
