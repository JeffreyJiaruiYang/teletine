import 'package:shared_preferences/shared_preferences.dart';
import 'package:otolith_ring/ui/companion.dart';
import 'package:otolith_ring/dev_mode.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/ble/pendant_controller.dart';
import 'package:otolith_ring/models/app_models.dart';
import 'package:otolith_ring/ui/home_screen.dart';
import 'package:otolith_ring/storage/local_db.dart';
import 'package:otolith_ring/ui/blobmoji.dart';
import 'package:otolith_ring/llm/organizer_service.dart';
import 'package:otolith_ring/theme/paper_theme.dart';

import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

class _TestBle extends ReactiveBlePlatform {
  @override
  Future<void> initialize() async {}
  @override
  Stream<BleStatus> get bleStatusStream => const Stream.empty();
  @override
  Stream<ConnectionStateUpdate> get connectionUpdateStream =>
      const Stream.empty();
  @override
  Stream<CharacteristicValue> get charValueUpdateStream => const Stream.empty();
}

class _CalendarDb extends LocalDb {
  @override
  Future<Map<String, String>> dailySoundEvents(
    String from,
    String until,
    Iterable<String> events,
  ) async {
    final today = DateTime.now();
    return {
      for (final (n, key) in ['BGM', 'Cat', 'Singing', 'Laughter'].indexed)
        todayYmd(DateTime(today.year, today.month, today.day - n * 2)): key,
    };
  }

  @override
  Future<List<TranscriptLine>> loadDayTranscripts(String day) async =>
      day != todayYmd()
      ? []
      : [
          TranscriptLine(
            day: day,
            time: '08:21:00',
            text: '今天去河边走走吧。',
            emotion: 'HAPPY',
          ),
          TranscriptLine(
            day: day,
            time: '08:23:13',
            text: '（音乐）',
            event: 'BGM',
            dropReason: '音乐',
            me: false,
          ),
          TranscriptLine(
            day: day,
            time: '08:27:25',
            text: '（音乐）',
            event: 'BGM',
            dropReason: '音乐',
            me: false,
          ),
          TranscriptLine(
            day: day,
            time: '11:21:00',
            text: '（猫叫）',
            event: 'Cat',
            dropReason: '猫叫',
          ),
          TranscriptLine(
            day: day,
            time: '13:11:00',
            text: '（唱歌）',
            event: 'Singing',
            dropReason: '唱歌',
          ),
          TranscriptLine(
            day: day,
            time: '13:11:30',
            text: '（哭声）',
            event: 'Crying',
            dropReason: '哭声',
          ),
          TranscriptLine(
            day: day,
            time: '15:11:30',
            text: '杂音',
            event: 'BGM',
            dropReason: '幻听',
          ),
        ];
  @override
  Future<Map<String, dynamic>> loadDayCache(String day) async =>
      day != todayYmd()
      ? {}
      : {
          'today': {
            'headline': '沿着河岸，走到面包店',
            'highlights': ['在桥边听了两首歌。', '带回两个刚出炉的可颂。'],
          },
        };
}

class _PreviewController extends PendantController {
  final _previewOrganizer = OrganizerService(_CalendarDb());
  @override
  OrganizerService get organizer => _previewOrganizer;
  @override
  Future<void> deleteItem(int id) async {
    items.removeWhere((i) => i.id == id);
    notifyListeners();
  }

  @override
  Future<void> restoreItem(RingItem item) async {
    items.add(item);
    notifyListeners();
  }

  @override
  Future<void> toggleItemDone(RingItem task) async {
    task.done = !task.done;
    notifyListeners();
  }
}

void main() {
  test(
    'Sound-only entries stay in the calendar and out of AI dialogue',
    () async {
      final d = await OrganizerService(_CalendarDb()).loadDayVoice(todayYmd());
      expect(d.segments.single.lines.length, 1);
      final tags = groupVoiceTags(d.taggedLines);
      expect(tags.singleWhere((g) => g.badge.key == 'BGM').lines.length, 3); // 唱歌并入音乐
      expect(tags.singleWhere((g) => g.tone).badge.key, 'HAPPY');
      expect(tags.any((g) => g.badge.key == 'Crying'), isTrue);
      expect(groupVoiceTags([]), isEmpty);
    },
  );
  testWidgets('Tide follows the latest selection and respects reduced motion', (
    t,
  ) async {
    Future<void> pick(int index, {bool reduced = false}) => t.pumpWidget(
      MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: CompanionScene(
            style: FriendStyle(preset: index),
            palette: PaperPalette.fromSeed(
              Brightness.light,
              companionPresets[index].id,
            ),
            history: const [],
            builder: (style) => Text(style.look.name),
          ),
        ),
      ),
    );
    await pick(0);
    await pick(1);
    await t.pump(const Duration(milliseconds: 200));
    await pick(2);
    expect(find.text('小麦'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('蓝莓'), findsOneWidget);
    await t.pumpAndSettle();
    await pick(4, reduced: true);
    expect(find.text('饼饼'), findsOneWidget);
    await pick(0, reduced: true);
    expect(find.text('小麦'), findsOneWidget);
  });

  test(
    'All presets keep their names and distinct light and dark themes',
    () async {
      SharedPreferences.setMockInitialValues({});
      await FriendStyle.load();

      addTearDown(() => companion.value = const FriendStyle());
      for (final brightness in Brightness.values) {
        expect(
          companionPresets
              .map((p) => PaperPalette.fromSeed(brightness, p.id).sky)
              .toSet()
              .length,
          5,
        );
      }
      for (var i = 0; i < companionPresets.length; i++) {
        expect(await FriendStyle(preset: i, name: '豆豆').save(), isTrue);
        companion.value = const FriendStyle();
        await FriendStyle.load();
        expect(companion.value.preset, i);
        expect(companion.value.name, '豆豆');
      }
    },
  );

  test('饼饼 survives upgrade and can be picked again', () async {
    SharedPreferences.setMockInitialValues({
      'teletine.friend.v2': <String>['4', '豆豆'],
    });
    await FriendStyle.load();
    expect(companion.value.name, '豆豆');
    expect(companion.value.look.id, 'bingbing');
    expect(await const FriendStyle(preset: 0, name: '小麦').save(), isTrue);
    await FriendStyle.load();
    expect(companion.value.preset, 0);
    expect(await const FriendStyle(preset: bingbingIndex).save(), isTrue);
    await FriendStyle.load();
    expect(companion.value.look.id, 'bingbing');
  });

  test('New users start with 饼饼', () async {
    SharedPreferences.setMockInitialValues({});
    await FriendStyle.load();
    expect(companion.value.preset, bingbingIndex);
    expect(companion.value.name, '饼饼');
  });

  testWidgets('Logo easter egg turns developer mode on and off', (t) async {
    SharedPreferences.setMockInitialValues({});
    await loadDevMode();
    expect(devMode.value, isFalse);
    await t.pumpWidget(
      const MaterialApp(home: Scaffold(body: AboutTeletine())),
    );
    for (var i = 0; i < 5; i++) {
      await t.tap(find.byKey(const Key('teletine-logo')));
      await t.pump();
    }
    expect(find.textContaining('不加密'), findsOneWidget);
    await t.ensureVisible(find.text('我了解风险，打开'));
    await t.tap(find.text('我了解风险，打开'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(devMode.value, isTrue);
    expect((await SharedPreferences.getInstance()).getBool('dev_mode'), isTrue);
    await t.ensureVisible(find.text('关闭开发者模式'));
    await t.tap(find.text('关闭开发者模式'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(devMode.value, isFalse);
  });

  testWidgets('Mascot, editor and device controls', (t) async {
    // Home creates a player before the transcript tab is opened.
    const audio = 'xyz.luan/audioplayers';
    final messenger = t.binding.defaultBinaryMessenger;
    void stub(String name) => messenger.setMockMethodCallHandler(
      MethodChannel(name),
      (_) async => null,
    );
    stub('$audio.global');
    stub('$audio.global/events');
    messenger.setMockMethodCallHandler(const MethodChannel(audio), (
      call,
    ) async {
      if (call.method == 'create') {
        stub('$audio/events/${call.arguments['playerId']}');
      }
      return null;
    });
    // 这个用例验证旧版主页的控件，沿用「选过小麦」的老用户
    SharedPreferences.setMockInitialValues({
      'teletine.friend.v2': <String>['0', '小麦'],
    });
    await FriendStyle.load();
    const capture = bool.fromEnvironment('SCREENSHOTS');
    if (capture) {
      await t.runAsync(() async {
        for (final family in [
          'sans-serif',
          'Roboto',
          'Ahem',
          'MaterialIcons',
        ]) {
          final loader = FontLoader(family);
          loader.addFont(
            family == 'MaterialIcons'
                ? rootBundle.load('fonts/MaterialIcons-Regular.otf')
                : File('C:/Windows/Fonts/msyh.ttc')
                      .readAsBytes()
                      .then((b) => ByteData.sublistView(b)),
          );
          await loader.load();
        }
      });
    }
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 800);
    addTearDown(t.view.reset);
    final platform = ReactiveBlePlatform.instance;
    ReactiveBlePlatform.instance = _TestBle();
    addTearDown(() => ReactiveBlePlatform.instance = platform);
    final c = _PreviewController()
      ..linkState = 'connected'
      ..battery = 86
      ..transcripts = List.generate(
        300,
        (i) => TranscriptLine(day: todayYmd(), time: '09:00', text: '测试 $i'),
      )
      ..asrReady = true;
    c.items = [
      for (final (n, s) in ['给窗台上的薄荷浇水', '去面包店买两个可颂', '整理周末散步的照片'].indexed)
        RingItem(
          id: n,
          kind: 'task',
          text: s,
          time: nowStamp(),
          repeat: n == 0 ? 'daily' : null,
          when: n == 1 ? '18:30' : null,
        ),
    ];
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: ValueListenableBuilder<FriendStyle>(
          valueListenable: companion,
          builder: (context, style, _) => MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: PaperPalette.theme(Brightness.light, style.look.id),
            darkTheme: PaperPalette.theme(Brightness.dark, style.look.id),
            home: HomeScreen(controller: c),
          ),
        ),
      ),
    );
    Future<void> snap(String name) async {
      await t.pump(const Duration(milliseconds: 400));
      if (!capture) return;
      await t.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 220));
      });
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(() async {
        final img =
            await (key.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage(pixelRatio: 2);
        final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
        await File('build/tide-$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        img.dispose();
      });
    }

    Future<void> checkBottomInset() async {
      t.view.padding = const FakeViewPadding(bottom: 24);
      t.view.viewPadding = const FakeViewPadding(bottom: 24);
      await t.pump();
      final bar =
          t.widget<Scaffold>(find.byType(Scaffold).first).bottomNavigationBar!
              as AnnotatedRegion<SystemUiOverlayStyle>;
      final material = bar.child as Material;
      expect(material.child, isA<SafeArea>());
      expect(material.color, bar.value.systemNavigationBarColor);
      expect(
        material.color,
        Theme.of(t.element(find.text('+ 随手记'))).colorScheme.surfaceContainerLow,
      );
      expect(
        t.getBottomLeft(find.text('+ 随手记')).dy,
        lessThan(t.view.physicalSize.height - 24),
      );
      t.view.resetPadding();
      t.view.resetViewPadding();
      await t.pump();
    }

    Future<void> calendar(String name) async {
      c.setTab('cal');
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      await snap('calendar-$name');
      final needsScroll = find.text('音乐 / 唱歌 3').evaluate().isEmpty;
      if (needsScroll) {
        await t.scrollUntilVisible(
          find.text('音乐 / 唱歌 3'),
          180,
          scrollable: find.descendant(
            of: find.byType(ListView).first,
            matching: find.byType(Scrollable),
          ).first,
        );
      }
      expect(find.text('音乐 / 唱歌 3'), findsOneWidget);
      if (needsScroll) {
        await t.drag(find.byType(ListView).first, const Offset(0, 900));
        await t.pump(const Duration(milliseconds: 500));
      }
      if (name == 'cat') {
        await t.tap(find.text('音乐 / 唱歌 3'));
        await t.pump();
        await snap('calendar-sound');
        expect(find.text('08:23:13'), findsOneWidget);
        await t.tap(find.byTooltip('关闭'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        await t.tap(find.byTooltip('上一周'));
        await t.pump();
        await t.pump();
        expect(find.text('音乐 / 唱歌 3'), findsNothing);
        await t.tap(find.text('今天'));
        await t.pump();
        await t.pump();
        await t.tap(find.byIcon(Icons.expand_more_rounded).first);
        await t.pump();
        await snap('calendar-month');
        expect(find.byTooltip('下一月'), findsOneWidget);
        final selected = find.text('${DateTime.now().day}').last;
        await t.ensureVisible(selected);
        await t.tap(selected);
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
        expect(find.byTooltip('下一周'), findsOneWidget);
        await t.drag(find.byType(ListView).first, const Offset(0, 650));
        await t.pump(const Duration(milliseconds: 400));
      }
      c.setTab('task');
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
    }

    await calendar('wheat');
    await snap('home');
    expect(find.text('转写'), findsOneWidget);
    expect(find.text('300'), findsNothing);
    Future<void> openActions(String name) async {
      await t.tap(find.byTooltip('更多操作').first);
      await t.pump();
      await snap(name);
      expect(find.text('编辑'), findsOneWidget);
      expect(find.text('删除'), findsOneWidget);
      expect(t.getCenter(find.text('删除')).dy, t.getCenter(find.text('编辑')).dy);
    }

    final nextRow = t
        .getTopLeft(find.textContaining('给窗台上的薄荷浇水', findRichText: true))
        .dy;
    await openActions('menu');
    expect(
      t.getTopLeft(find.textContaining('给窗台上的薄荷浇水', findRichText: true)).dy,
      greaterThan(nextRow),
    );
    await t.tap(find.byTooltip('更多操作').first);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byTooltip('收起操作'), findsOneWidget);
    await t.tap(find.text('删除'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('给窗台上的薄荷浇水', findRichText: true), findsNothing);
    await t.tap(find.text('撤销'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(
      find.textContaining('给窗台上的薄荷浇水', findRichText: true),
      findsOneWidget,
    );
    await openActions('menu');
    await t.tapAt(const Offset(12, 12));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('删除'), findsNothing);
    expect(find.text('小麦'), findsOneWidget);
    expect(find.text('说「帮我记一下」'), findsOneWidget);
    await checkBottomInset();
    for (var i = 0; i < c.waveHistory.length; i++) {
      final l = (i - 62).abs();
      c.waveHistory[i] = l < 16 ? (16 - l) * .007 : (i % 18) * .001;
    }
    // 超长段落（比如视频旁白被认成我）也要能点到「其实不是我」
    c.transcripts = [
      ...c.transcripts,
      TranscriptLine(day: todayYmd(), time: '20:01', text: '视频旁白${'今年国民经济总体回升向好，' * 40}', me: true),
    ];
    c.setTab('said');
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.textContaining('视频旁白').last);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    final notMe = find.text('其实不是我（改为别人）');
    await t.ensureVisible(notMe);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(t.getRect(notMe).bottom, lessThanOrEqualTo(800));
    Navigator.of(t.element(notMe)).pop();
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    c.heard = const HeardBanner(text: '录音中…', busy: true);
    c.setTab('task');
    await t.pump();
    await snap('listening');
    c.heard = const HeardBanner(text: '对吊坠说「帮我记一下」，再说想记的事。', isDefault: true);
    c.waveHistory.fillRange(0, c.waveHistory.length, 0);
    c.setTab('task');
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    final now = DateTime.now();
    expect(
      find.text('${now.month} 月 ${now.day} 日　周${'一二三四五六日'[now.weekday - 1]}'),
      findsOneWidget,
    );
    await t.tap(find.byType(Friend).first);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('饼饼'), findsOneWidget); // 饼饼常驻在搭档列表里
    await snap('locked');
    Future<void> settleSheet() async {
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
    }

    Navigator.pop(t.element(find.text('就它了')));
    await settleSheet();
    await t.tap(find.byTooltip('设置'));
    await settleSheet();
    await t.tap(find.text('关于 Teletine'));
    await settleSheet();
    for (var i = 0; i < 4; i++) {
      await t.tap(find.byKey(const Key('teletine-logo')));
      await t.pump();
    }
    expect(companion.value.preset, 0);
    await snap('paws');
    await t.tap(find.byKey(const Key('teletine-logo')));
    await settleSheet();
    expect(find.text('饼饼的小工具箱'), findsOneWidget);
    await snap('discovery');
    await t.ensureVisible(find.text('先不了'));
    await t.tap(find.text('先不了'));
    await settleSheet();
    expect(devMode.value, isFalse);
    expect(companion.value.preset, 0);
    Navigator.pop(t.element(find.text('关于 Teletine')));
    await settleSheet();
    await FriendStyle.load();
    await t.tap(find.byType(Friend).first);
    await settleSheet();
    expect(find.text('饼饼'), findsOneWidget);
    await snap('studio');
    await t.tap(find.text('饼饼'));
    await settleSheet();
    await t.tap(find.text('就它了'));
    await settleSheet();
    expect(companion.value.look.id, 'bingbing');
    await snap('crest');
    await t.pump(const Duration(seconds: 3));
    await calendar('cat');
    await snap('custom');
    await checkBottomInset();
    companion.value = const FriendStyle();
    await FriendStyle.load();
    expect(companion.value.name, '饼饼');
    expect(companion.value.preset, 4);
    await openActions('menu-cat');
    await t.tap(find.text('编辑'));
    await settleSheet();
    await settleSheet();
    await snap('edit');
    expect(find.text('保存修改'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    // 顶栏只剩一个状态图标，点开是设备页（二级页面）
    expect(find.byTooltip('声纹与设备'), findsNothing);
    await t.tap(find.byTooltip('设备'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await snap('device');
    expect(find.text('固件与设备'), findsOneWidget);
    expect(find.textContaining('⚡'), findsNothing);
    Navigator.of(t.element(find.text('固件与设备'))).pop();
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await t.tap(find.text('备忘'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    // 对话搬到了主页：切标签页不打断聊天，也不再弹「聊两句」面板
    expect(find.text('怕忘的事，交给我吧。'), findsNothing);
    expect(find.byTooltip('静音（点一下让她出声）'), findsOneWidget);
    await t.tap(find.text('任务'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.bySemanticsLabel('完成任务').first);
    await t.pump();
    await snap('done');
    expect(find.text('又完成一件，击个掌！'), findsOneWidget);
    await t.pump(const Duration(seconds: 3));
    await t.pump(const Duration(milliseconds: 300));
    t.view.physicalSize = const Size(320, 580);
    t.binding.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(t.binding.platformDispatcher.clearPlatformBrightnessTestValue);
    await t.pump();
    await t.pump(const Duration(milliseconds: 800));
    await calendar('night');
    await snap('night');
    await openActions('menu-night');
    await t.tapAt(const Offset(12, 12));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('饼饼'), findsOneWidget);
    expect(find.textContaining('日　周'), findsNothing);
    await checkBottomInset();
    await t.tap(find.text('+ 随手记'));
    await t.pump();
    t.view.viewInsets = const FakeViewPadding(bottom: 260);
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('记下'), findsOneWidget);
    if (capture) {
      t.view.viewInsets = const FakeViewPadding();
      t.view.physicalSize = const Size(640, 480);
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: const Directionality(
            textDirection: TextDirection.ltr,
            child: _Outfits(),
          ),
        ),
      );
      await snap('outfits');
    }
    await t.pumpWidget(const SizedBox());
  });
}

class _Outfits extends StatelessWidget {
  const _Outfits();
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xffd6eee7),
    child: Wrap(
      children: [
        for (int n = 0; n < companionPresets.length; n++)
          Friend(
            size: 160,
            style: FriendStyle(preset: n, name: companionPresets[n].name),
          ),
      ],
    ),
  );
}
