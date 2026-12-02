import 'package:flutter_test/flutter_test.dart';
import 'package:iduanju_desktop/core/app_controller.dart';
import 'package:iduanju_desktop/core/models.dart';

void main() {
  group('AppController.shouldMarkFirstFrameReady', () {
    test('stays false when only dimensions/duration arrive before playback advances', () {
      expect(
        AppController.shouldMarkFirstFrameReady(
          width: 1280,
          height: 720,
          position: Duration.zero,
          buffering: true,
        ),
        isFalse,
      );
      expect(
        AppController.shouldMarkFirstFrameReady(
          width: 1280,
          height: 720,
          position: Duration.zero,
          buffering: false,
        ),
        isFalse,
      );
      expect(
        AppController.shouldMarkFirstFrameReady(
          width: 1280,
          height: 720,
          position: const Duration(milliseconds: 500),
          buffering: true,
        ),
        isFalse,
      );
    });

    test('becomes true once buffering ends and playback timeline advances', () {
      expect(
        AppController.shouldMarkFirstFrameReady(
          width: 1280,
          height: 720,
          position: const Duration(milliseconds: 80),
          buffering: false,
        ),
        isTrue,
      );
      expect(
        AppController.shouldMarkFirstFrameReady(
          width: 0,
          height: 0,
          position: const Duration(milliseconds: 350),
          buffering: false,
        ),
        isTrue,
      );
    });
  });

  group('Issue #62 & #56: live playback speed & video volume settings', () {
    test('effectiveRateFor locks live channels to 1.0x while preserving VOD rate', () {
      expect(AppController.effectiveRateFor(2.0, isLive: true), 1.0);
      expect(AppController.effectiveRateFor(0.5, isLive: true), 1.0);
      expect(AppController.effectiveRateFor(1.75, isLive: false), 1.75);
      expect(AppController.effectiveRateFor(5.0, isLive: false), 3.0);
      expect(AppController.effectiveRateFor(0.1, isLive: false), 0.5);
    });

    test('AppSettings.videoVolume defaults to 1.0 and round-trips with clamping', () {
      const defaults = AppSettings();
      expect(defaults.videoVolume, 1.0);

      final parsed = AppSettings.fromJson({'videoVolume': 0.35});
      expect(parsed.videoVolume, closeTo(0.35, 1e-6));
      expect(parsed.toJson()['videoVolume'], closeTo(0.35, 1e-6));

      expect(AppSettings.fromJson({'videoVolume': -0.4}).videoVolume, 0.0);
      expect(AppSettings.fromJson({'videoVolume': 1.8}).videoVolume, 1.0);
      expect(AppSettings.fromJson(const {}).videoVolume, 1.0);
    });
  });
}
