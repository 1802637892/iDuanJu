import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';
import 'core/app_controller.dart';
import 'screens/desktop_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await windowManager.ensureInitialized();

  const windowOptions = WindowOptions(
    size: Size(1360, 860),
    minimumSize: Size(960, 640),
    center: true,
    backgroundColor: Color(0xFF0A0A0C),
    titleBarStyle: TitleBarStyle.hidden,
    title: 'i短剧',
  );
  windowManager.waitUntilReadyToShow(windowOptions, () async {
    await windowManager.show();
    await windowManager.focus();
  });

  final controller = AppController();
  controller.bootstrap();
  runApp(IDuanJuDesktopApp(controller: controller));
}

class IDuanJuDesktopApp extends StatelessWidget {
  final AppController controller;
  const IDuanJuDesktopApp({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (_, _) {
        final dark = controller.settings.darkMode;
        return MaterialApp(
          title: 'i短剧',
          debugShowCheckedModeBanner: false,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          theme: ThemeData(
            brightness: Brightness.light,
            scaffoldBackgroundColor: const Color(0xFFF6F5F1),
            useMaterial3: true,
          ),
          darkTheme: ThemeData(
            brightness: Brightness.dark,
            scaffoldBackgroundColor: const Color(0xFF0A0A0C),
            useMaterial3: true,
          ),
          home: DesktopShell(ctrl: controller),
        );
      },
    );
  }
}
