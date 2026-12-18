import 'ui/companion.dart';
import 'ui/audio_lab.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:permission_handler/permission_handler.dart';

import 'ble/pendant_controller.dart';
import 'theme/paper_theme.dart';
import 'ui/home_screen.dart';
import 'ui/v2/biscuit_home.dart';
import 'ui/onboarding.dart';

final controller = PendantController();

@pragma('vm:entry-point')
void startCallback() => FlutterForegroundTask.setTaskHandler(_KeepAliveTask());

class _KeepAliveTask extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}
  @override
  void onRepeatEvent(DateTime timestamp) {}
  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // FunASR 模型许可要求署名并保留模型名：把原文放进「全部许可全文」页
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString('assets/licenses/FUNASR_MODEL_LICENSE.txt');
    yield LicenseEntryWithLineBreaks(['SenseVoiceSmall (FunASR Model License v1.1)'], text);
  });
  FlutterForegroundTask.initCommunicationPort();
  await FriendStyle.load();
  runApp(const OtolithApp());
}

class OtolithApp extends StatefulWidget {
  const OtolithApp({super.key});

  @override
  State<OtolithApp> createState() => _OtolithAppState();
}

class _OtolithAppState extends State<OtolithApp> {
  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.notification,
      Permission.locationWhenInUse,
    ].request();

    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'otolith_ble',
        channelName: 'Otolith 吊坠监听',
        channelImportance: NotificationChannelImportance.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );

    const notifIcon = NotificationIcon(
      metaDataName: 'com.coilfish.teletine.notification_icon',
    );
    if (!await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.startService(
        notificationTitle: 'Every day leaves a ring.',
        notificationText: '正在后台接收吊坠语音与六轴推牌信号（声音留在本地）',
        notificationIcon: notifIcon,
        callback: startCallback,
      );
    } else {
      await FlutterForegroundTask.updateService(notificationIcon: notifIcon);
    }

    await controller.start();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<FriendStyle>(
      valueListenable: companion,
      builder: (context, style, _) {
        final id = style.look.id;
        final brightness = MediaQuery.platformBrightnessOf(context);
        final isDark = brightness == Brightness.dark;
        SystemChrome.setSystemUIOverlayStyle(
          SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: isDark
                ? Brightness.light
                : Brightness.dark,
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarContrastEnforced: false,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarIconBrightness: isDark
                ? Brightness.light
                : Brightness.dark,
          ),
        );

        return MaterialApp(
          title: 'Teletine',
          debugShowCheckedModeBanner: false,
          theme: PaperPalette.theme(Brightness.light, id),
          darkTheme: PaperPalette.theme(Brightness.dark, id),
          themeMode: ThemeMode.system,
          themeAnimationDuration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 680),
          home: WithForegroundTask(
            child: OnboardingGate(
              controller: controller,
              child: const bool.fromEnvironment('AUDIO_LAB')
                  ? AudioLab(controller: controller)
                  // 默认用原来的主页；极简新主页先留着，用 --dart-define=NEW_HOME=true 打开
                  : const bool.fromEnvironment('NEW_HOME')
                  ? BiscuitHome(controller: controller)
                  : HomeScreen(controller: controller),
            ),
          ),
        );
      },
    );
  }
}
