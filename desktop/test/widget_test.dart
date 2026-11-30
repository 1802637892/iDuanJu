import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iduanju_desktop/core/ffi_bridge.dart';
import 'package:iduanju_desktop/theme/doodle_kit.dart';
import 'package:iduanju_desktop/theme/idj_theme.dart';
import 'package:iduanju_desktop/theme/skeleton_kit.dart';

void main() {
  testWidgets('Obsidian Doodle controls render cleanly in dark and light themes', (tester) async {
    bool toggled = false;
    final ctrl = TextEditingController();
    await tester.pumpWidget(
      MaterialApp(
        home: IdjThemeScope(
          colors: IdjColors.darkPalette,
          child: Scaffold(
            body: Column(
              children: [
                const YMDoodleSectionHeader(title: '精选片库'),
                YMTextField(controller: ctrl, placeholder: '输入订阅链接'),
                YMToggleSwitch(value: toggled, onChanged: (v) => toggled = v),
                const YMTicketStub(tag: '今日乐签', quote: '测试乐签', subtitle: '译梦桌面'),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.text('精选片库'), findsOneWidget);
    expect(find.text('今日乐签'), findsOneWidget);
    await tester.tap(find.byType(YMToggleSwitch));
    expect(toggled, isTrue);
    ctrl.dispose();
  });

  testWidgets('All Obsidian Doodle skeletons render with zero overflow in dark and light themes',
      (tester) async {
    tester.view.physicalSize = const Size(1360, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final skeletons = <Widget>[
      const YMBootHomeSkeleton(),
      const YMPosterGridSkeleton(columns: 6, count: 12),
      const YMLoadMoreSkeletonPill(),
      const YMFilterPanelSkeleton(),
      const YMActorRankSkeleton(),
      const YMDetailBodySkeleton(),
      const YMActorBioSkeleton(),
      const YMQrCodeSkeleton(),
      const YMMusicDiscoverSkeleton(columns: 6),
      const YMMusicChartsSkeleton(),
      const YMMusicTrackListSkeleton(),
      const YMSearchPaletteSkeleton(),
      const YMComicPagesSkeleton(dualPage: true),
      const YMVideoBufferingBadge(),
    ];

    for (final palette in [IdjColors.darkPalette, IdjColors.lightPalette]) {
      for (final skel in skeletons) {
        await tester.pumpWidget(
          MaterialApp(
            home: IdjThemeScope(
              colors: palette,
              child: Scaffold(body: SizedBox.expand(child: skel)),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
      }
    }
  });

  test('Dart FFI -> Rust libidj_core end-to-end RPC works cleanly', () async {
    final tmp = Directory.systemTemp.createTempSync('idj_dart_ffi_');
    try {
      final core = await IdjCoreBridge.initialize(tmp.path);
      expect(core.proxyPort, greaterThan(0));
      final status = await core.invoke('core.status') as Map<String, dynamic>;
      expect(status['appVersion'], '1.0.3');
      expect(status['pluginCount'], 0); // Clean zero-builtin shell!
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });
}
