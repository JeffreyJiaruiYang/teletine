import 'package:flutter/material.dart';

import '../ble/pendant_controller.dart';
import '../models/app_models.dart';
import '../theme/paper_theme.dart';
import 'battery_chart_sheet.dart';
import 'common.dart';
import 'settings_sheet.dart';

/// 设备页（二级页面）：从首页顶栏的状态图标进来。
/// 从上到下：饼干状态（含电量曲线）→ 今天推牌 → 声纹 → 固件与设备 → 诊断（折叠）。
class DevicePage extends StatefulWidget {
  const DevicePage({super.key, required this.controller});

  final PendantController controller;

  @override
  State<DevicePage> createState() => _DevicePageState();
}

class _DevicePageState extends State<DevicePage> {
  bool _slideMore = false;
  bool _diagOpen = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  String _audioStats(PendantController c) {
    final link = c.audioLink;
    final coverage = link.coverage;
    if (coverage == null) return '';
    final rate = (coverage * 100).round();
    final priority = link.high ? '高优先级' : '普通优先级';
    final details = link.kbps == null
        ? ''
        : 'TB2 · ${link.kbps} kbps · 积压 ${link.backlog * 20} ms · 缺失 ${link.missingFrames * 20} ms\n';
    return '音频接收速度 $rate% · $priority\n$details';
  }

  String _dur(int s) {
    final h = s ~/ 3600, m = (s % 3600) ~/ 60;
    return h > 0 ? '$h 小时 $m 分' : '$m 分';
  }

  void _settings(PaperPalette pal) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => SettingsSheet(controller: widget.controller, palette: pal),
      );

  Widget _section(PaperPalette pal, String title) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 22, 4, 8),
        child: Text(title, style: pal.typeStyle(size: 11.5, color: pal.muted, letterSpacing: 0.6)),
      );

  String _voiceText(PendantController c) {
    if (c.enrollStatusText != null && c.enrollingVoice) return c.enrollStatusText!;
    if (!c.settings.voiceCheckEnabled) return '关闭（谁说都算）';
    if (!c.speakerModelAvailable) return '未安装声纹模型';
    if (c.voiceprintMismatch) return '已升级 ${c.speakerModelLabel}，需重新录入';
    return c.voiceEnrolled
        ? '${c.voiceSampleCount} 个样本 · 门槛 ${c.settings.speakerThreshold.toStringAsFixed(2)}'
        : '未录入';
  }

  VoidCallback? _voiceTap(PendantController c, PaperPalette pal) => c.settings.voiceCheckEnabled && !c.enrollingVoice
              ? () {
                  if (!c.voiceEnrolled || c.voiceprintMismatch) {
                    c.startVoiceEnroll(append: false);
                    return;
                  }
                  showModalBottomSheet<void>(
                    context: context,
                    backgroundColor: pal.paper,
                    showDragHandle: true,
                    builder: (ctx) => SafeArea(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(18, 4, 18, 20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text('声纹管理（${c.speakerModelLabel}）', style: pal.headStyle(size: 17)),
                            const SizedBox(height: 6),
                            Text(
                              '当前已有 ${c.voiceSampleCount} 个声纹样本，门槛 ${c.settings.speakerThreshold.toStringAsFixed(2)}。不同场景（安静/室外/轻声）追加补录会更稳。',
                              style: pal.serifStyle(size: 13.5, color: pal.muted),
                            ),
                            const SizedBox(height: 14),
                            BigButton(
                              label: '追加补录 10 秒（推荐）',
                              pal: pal,
                              onPressed: () {
                                Navigator.pop(ctx);
                                c.startVoiceEnroll(append: true);
                              },
                            ),
                            const SizedBox(height: 8),
                            BigButton(
                              label: '清空并重新录入 15 秒',
                              pal: pal,
                              outline: true,
                              onPressed: () {
                                Navigator.pop(ctx);
                                c.startVoiceEnroll(append: false);
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }
              : null;

  Future<void> Function() _unbind(PendantController c) => () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('解除蓝牙加密绑定？'),
                content: const Text(
                  '解绑后吊坠会清除当前机主配对，可立即给其他手机或余音 App 配对连接。\n\n若后续还要连回本机，请在系统「设置 → 蓝牙」中先忽略该设备。',
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
                  TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('解绑')),
                ],
              ),
            );
            if (ok == true) {
              final done = await c.unbindPendant();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(done ? '已解除绑定，现在可由其他设备配对连接' : '解绑指令发送失败，请重试')),
                );
              }
            }
          };

  // ---------------- 1. 饼干状态 ----------------
  Widget _statusCard(PendantController c, PaperPalette pal) {
    final connected = c.linkState == 'connected';
    final remain = connected && !c.batteryCharging
        ? batteryRemainingText(c.batteryHistory, c.battery)
        : null;
    final link = connected
        ? '已连接 ${_dur(c.sessionSecs)}${c.bleEncrypted ? ' · 加密' : ''}'
        : (c.linkState == 'disconnected' ? '未连接 · 重连中' : '未连接 · 正在找吊坠');
    return PaperCard(
      pal: pal,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(c.deviceName ?? 'Teletine 饼干', style: pal.serifStyle(size: 16, weight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(link, style: pal.typeStyle(size: 12, color: connected ? pal.muted : pal.accent)),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(c.battery == null ? '— %' : '${c.battery}%', style: pal.headStyle(size: 30)),
              const SizedBox(width: 10),
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    if (c.batteryCharging) ...[
                      Icon(Icons.battery_charging_full_rounded, size: 16, color: pal.accent),
                      const SizedBox(width: 3),
                    ],
                    Text(
                      c.batteryCharging ? '充电中' : (connected ? '使用电池' : ''),
                      style: pal.serifStyle(size: 13, color: c.batteryCharging ? pal.accent : pal.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (remain != null) ...[
            const SizedBox(height: 4),
            Text(remain, style: pal.typeStyle(size: 11.5)),
          ],
          const SizedBox(height: 12),
          BatteryChartView(palette: pal, history: c.batteryHistory),
          const SizedBox(height: 4),
          Text('最近 48 小时 · 虚线为关机或断开', style: pal.typeStyle(size: 10.5, color: pal.muted)),
          if (!connected) ...[
            const SizedBox(height: 12),
            HairlineButton(label: '立即重连', palette: pal, onPressed: c.manualReconnect),
          ],
        ],
      ),
    );
  }

  // ---------------- 2. 今天推牌 ----------------
  Widget _slideCard(PendantController c, PaperPalette pal) {
    final td = c.slideToday;
    final now = DateTime.now();
    final days = [
      for (var i = 6; i >= 0; i--) todayYmd(DateTime(now.year, now.month, now.day - i)),
    ];
    final counts = [for (final d in days) c.slideDays[d] ?? 0];
    final top = counts.fold<int>(1, (m, v) => v > m ? v : m);
    return PaperCard(
      pal: pal,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text('${td.total}', style: pal.headStyle(size: 30)),
              const SizedBox(width: 6),
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text('下', style: pal.serifStyle(size: 13, color: pal.muted)),
              ),
              const Spacer(),
              SizedBox(
                height: 34,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var i = 0; i < 7; i++)
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: Container(
                          width: 7,
                          height: 4 + 30 * counts[i] / top,
                          decoration: BoxDecoration(
                            color: i == 6 ? pal.accent : pal.line,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            c.settings.imuCounting ? '六轴 + 声音计数（实验）· 近 7 天' : '声音计数（实验）· 近 7 天',
            style: pal.typeStyle(size: 11.5, color: pal.muted),
          ),
          if (c.slideLiveText.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(c.slideLiveText, style: pal.typeStyle(size: 11)),
          ],
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _slideMore = !_slideMore),
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(children: [
                Text(_slideMore ? '收起' : '计数方式与校准', style: pal.serifStyle(size: 12.5, color: pal.accent)),
                Icon(_slideMore ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: pal.accent),
              ]),
            ),
          ),
          if (_slideMore) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: c.settings.imuCounting,
              onChanged: (v) => c.updateSettings(c.settings.copyWith(imuCounting: v)),
              title: Text('用六轴计数（实验）', style: pal.typeStyle(size: 12)),
              subtitle: Text('更准，但饼干更费电。之后会换成霍尔传感器。', style: pal.typeStyle(size: 10.5)),
            ),
            if (c.settings.imuCounting) ...[
              Text('推 ${td.slide} · 旋 ${td.spin} · 轻推 ${td.slideQuiet}', style: pal.typeStyle(size: 11.5)),
              Text(c.slideMetaText, style: pal.typeStyle(size: 11)),
              const SizedBox(height: 8),
              Wrap(spacing: 6, runSpacing: 6, children: [
                HairlineButton(label: '录入推/旋牌 15s', palette: pal, compact: true,
                    onPressed: c.slideCalibrating ? null : () => c.startSlideCalibration('pos')),
                HairlineButton(label: '录入干扰 15s', palette: pal, compact: true, secondary: true,
                    onPressed: c.slideCalibrating ? null : () => c.startSlideCalibration('neg')),
                HairlineButton(label: '重置', palette: pal, compact: true, secondary: true,
                    onPressed: c.slideCalibrating ? null : c.resetSlideModel),
              ]),
            ],
          ],
        ],
      ),
    );
  }

  // ---------------- 4. 固件与设备 ----------------
  Widget _firmwareCard(PendantController c, PaperPalette pal) {
    final connected = c.linkState == 'connected';
    final fw = c.firmwareVersion;
    final String fwText;
    Color? fwColor;
    if (!connected) {
      fwText = '连上后显示';
    } else if (fw == null || fw.isEmpty) {
      fwText = '读取中…';
    } else if (fw == kRecommendedFirmware) {
      fwText = '$fw · 最新';
    } else {
      fwText = '$fw · 推荐 $kRecommendedFirmware';
      fwColor = pal.accent;
    }
    return PaperCard(
      pal: pal,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(
        children: [
          InfoRow(label: '固件版本', value: fwText, valueColor: fwColor, pal: pal),
          InfoRow(label: '硬件', value: 'XIAO nRF52840 Sense', pal: pal, last: !(connected && c.bleEncrypted)),
          if (connected && c.bleEncrypted)
            InfoRow(label: '解除绑定', value: '换手机或给其他 App 用', pal: pal, last: true, onTap: _unbind(c)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    final c = widget.controller;
    final fwOld = c.linkState == 'connected' &&
        c.firmwareVersion != null &&
        c.firmwareVersion!.isNotEmpty &&
        c.firmwareVersion != kRecommendedFirmware;

    return Scaffold(
      backgroundColor: pal.paper,
      appBar: AppBar(
        backgroundColor: pal.paper,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        foregroundColor: pal.ink,
        title: Text('设备', style: pal.headStyle(size: 20)),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          children: [
            _statusCard(c, pal),
            if (fwOld) ...[
              const SizedBox(height: 10),
              Text('饼干上的固件不是这版 App 推荐的版本，插电脑刷一下新固件。',
                  style: pal.typeStyle(size: 11.5, color: pal.accent)),
            ],
            _section(pal, '今天推牌'),
            _slideCard(c, pal),
            _section(pal, '声纹'),
            PaperCard(
              pal: pal,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: InfoRow(
                label: '声纹（${c.speakerModelLabel}）',
                value: _voiceText(c),
                valueColor: c.voiceprintMismatch ? pal.accent : null,
                pal: pal,
                last: true,
                onTap: _voiceTap(c, pal),
              ),
            ),
            _section(pal, '固件与设备'),
            _firmwareCard(c, pal),
            const SizedBox(height: 14),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _diagOpen = !_diagOpen),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                child: Row(children: [
                  Text('诊断（出问题时才需要看）', style: pal.typeStyle(size: 11.5, color: pal.muted)),
                  Icon(_diagOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 16, color: pal.muted),
                ]),
              ),
            ),
            if (_diagOpen)
              PaperCard(
                pal: pal,
                child: Text(
                  '${_audioStats(c)}'
                  '收包 ${c.audioPackets} · 丢包 ${c.lostPackets}\n'
                  '合包 ${c.audioBundles} · 合计 ${c.bundledFrames} 帧 · 异常 ${c.invalidBundles}\n'
                  'Opus 解码 ${c.opusDecodedFrames} 帧${c.opusDecodeErrors > 0 ? ' · 错 ${c.opusDecodeErrors}' : ''}\n'
                  '六轴 ${!c.settings.imuCounting ? '已关闭（休眠）' : c.imuActive ? '100 Hz' : '未收到'} · 待整理 ${c.pendingCount} 条'
                  '${c.opusLastError != null ? '\n解码异常：${c.opusLastError}' : ''}',
                  style: pal.typeStyle(size: 11.5, height: 1.8),
                ),
              ),
            const SizedBox(height: 18),
            BigButton(label: '全部设置', pal: pal, outline: true, onPressed: () => _settings(pal)),
          ],
        ),
      ),
    );
  }
}
