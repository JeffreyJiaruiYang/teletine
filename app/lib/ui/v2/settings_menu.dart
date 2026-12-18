import 'package:flutter/material.dart';

import '../../ble/pendant_controller.dart';
import '../../theme/paper_theme.dart';
import '../companion.dart'; // includes AboutTeletine (part file)
import '../device_page.dart';
import '../home_screen.dart';
import '../settings_sheet.dart';

/// 多级设置：第一层只有分组，点进去才看到具体选项。
/// 暂时搁置的功能都在「开发者」里，代码保留，随时可以打开测试。
class SettingsMenuPage extends StatelessWidget {
  const SettingsMenuPage({super.key, required this.controller});
  final PendantController controller;

  void _section(BuildContext context, String section) {
    final pal = PaperPalette.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => SettingsSheet(controller: controller, palette: pal, section: section),
    );
  }

  void _push(BuildContext context, Widget page) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    final c = controller;

    Widget group(String title) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
          child: Text(title, style: pal.typeStyle(size: 12, weight: FontWeight.w700)),
        );
    Widget tile(IconData icon, String title, VoidCallback onTap, {String? sub}) => ListTile(
          leading: Icon(icon, color: pal.ink),
          title: Text(title, style: pal.serifStyle(size: 15)),
          subtitle: sub == null ? null : Text(sub, style: pal.typeStyle(size: 11.5)),
          trailing: Icon(Icons.chevron_right_rounded, color: pal.muted),
          onTap: onTap,
        );

    return Scaffold(
      backgroundColor: pal.paper,
      appBar: AppBar(
        backgroundColor: pal.paper,
        surfaceTintColor: Colors.transparent,
        title: Text('设置', style: pal.headStyle(size: 20)),
      ),
      body: ListenableBuilder(
        listenable: c,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            group('饼饼'),
            ListTile(
              leading: const Friend(size: 40),
              title: Text('我的搭档', style: pal.serifStyle(size: 15)),
              subtitle: ValueListenableBuilder(
                valueListenable: companion,
                builder: (_, style, _) => Text(style.name, style: pal.typeStyle(size: 11.5)),
              ),
              trailing: Icon(Icons.chevron_right_rounded, color: pal.muted),
              onTap: () => editFriend(context),
            ),

            group('设备'),
            tile(
              Icons.bluetooth_rounded,
              '饼干',
              () => _push(context, DevicePage(controller: c)),
              sub: c.linkState == 'connected'
                  ? '已连接${c.battery != null ? ' · 电量 ${c.battery}%' : ''}'
                  : '未连接',
            ),
            tile(Icons.refresh_rounded, '重新扫描', () {
              c.manualReconnect();
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('正在重新扫描…')));
            }),

            group('录音与转写'),
            tile(Icons.record_voice_over_outlined, '唤醒词与声纹', () => _section(context, 'wake')),
            tile(
              Icons.graphic_eq_rounded,
              '离线语音模型',
              () => _section(context, 'models'),
              sub: c.asrReady ? '已就绪' : '未安装',
            ),
            tile(Icons.auto_awesome_outlined, '本机整理', () => _section(context, 'organize')),

            group('隐私与数据'),
            ListTile(
              leading: Icon(Icons.lock_outline_rounded, color: pal.ink),
              title: Text('锁屏通知不显示内容', style: pal.serifStyle(size: 15)),
              subtitle: Text('只提示「记下了一条」，解锁后才能看到内容', style: pal.typeStyle(size: 11.5)),
            ),
            tile(Icons.storage_rounded, '数据与重新开始', () => _section(context, 'data')),

            group('其他'),
            tile(
              Icons.info_outline_rounded,
              '关于 Teletine',
              () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                useSafeArea: true,
                showDragHandle: true,
                builder: (_) => const AboutTeletine(),
              ),
            ),
            ExpansionTile(
              leading: Icon(Icons.code_rounded, color: pal.muted),
              title: Text('开发者', style: pal.serifStyle(size: 15, color: pal.muted)),
              children: [
                tile(
                  Icons.dashboard_customize_outlined,
                  '旧版完整界面',
                  () => _push(context, HomeScreen(controller: c)),
                  sub: '遥测、声纹条、推牌、环形日历、AI 整理与对话',
                ),
                tile(Icons.tune_rounded, '旧版一页式设置', () {
                  showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (_) => SettingsSheet(controller: c, palette: pal),
                  );
                }),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
