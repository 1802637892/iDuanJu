import 'package:flutter_test/flutter_test.dart';
import 'package:iduanju_desktop/core/app_controller.dart';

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
}
