import 'package:flutter/material.dart';

import '../ble/pendant_controller.dart';
import '../models/app_models.dart';
import '../theme/paper_theme.dart';
import 'battery_chart_sheet.dart';
import 'common.dart';
import 'settings_sheet.dart';

/// 设备页：从首页顶部的状态胶囊进来。平时不用看，出问题时才来。
class DevicePage extends StatefulWidget {
  const DevicePage({super.key, required this.controller});

  final PendantController controller;

  @override
  State<DevicePage> createState() => _DevicePageState();
}

class _DevicePageState extends State<DevicePage> {
  bool _slideOpen = false;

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

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    final c = widget.controller;
    final connected = c.linkState == 'connected';
    final engine = c.settings.isAiCore
        ? '手机 AI Core（离线）'
        : c.settings.apiConfigured
            ? c.settings.shortModelLabel
            : '未设置（先存为待整理）';
    String voice;
    if (!c.settings.voiceCheckEnabled) {
      voice = '关闭（谁说都算）';
    } else if (!c.speakerModelAvailable) {
      voice = '未安装声纹模型';
    } else if (c.voiceprintMismatch) {
      voice = '已升级 ${c.speakerModelLabel}，需重新录入';
    } else {
      voice = c.voiceEnrolled
          ? '${c.speakerModelLabel} · ${c.voiceSampleCount} 样本（门槛 ${c.settings.speakerThreshold.toStringAsFixed(2)}）'
          : '未录入（${c.speakerModelLabel} 就绪）';
    }
    if (c.enrollStatusText != null && c.enrollingVoice) voice = c.enrollStatusText!;
    final td = c.slideToday;

    return Scaffold(
      backgroundColor: pal.paper,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: GestureDetector(
                onTap: () => Navigator.pop(context),
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text('‹ 返回', style: pal.serifStyle(size: 14.5, color: pal.accent)),
                ),
              ),
            ),
            Text('设备', style: pal.headStyle(size: 26)),
            const SizedBox(height: 16),

            PaperCard(
              pal: pal,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(c.deviceName ?? 'Teletine 吊坠', style: pal.serifStyle(size: 16, weight: FontWeight.w600))),
                      Text(
                        connected
                            ? '${c.bleEncrypted ? '🔒 加密 · ' : ''}已连接 ${_dur(c.sessionSecs)}'
                            : (c.linkState == 'disconnected' ? '重连中…' : '扫描中…'),
                        style: pal.typeStyle(size: 12, color: connected ? pal.ink : pal.accent),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  GestureDetector(
                    onTap: () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      backgroundColor: Colors.transparent,
                      builder: (_) => BatteryChartSheet(
                        palette: pal,
                        currentPercent: c.battery,
                        charging: c.batteryCharging,
                        history: c.batteryHistory,
                      ),
                    ),
                    behavior: HitTestBehavior.opaque,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(c.battery == null ? '电量 —' : '电量 ${c.battery}%${c.batteryCharging ? ' · 充电中' : ''}',
                                style: pal.serifStyle(size: 13.5, color: pal.muted)),
                            const Spacer(),
                            Text('电量曲线 ›', style: pal.serifStyle(size: 13, color: pal.accent)),
                          ],
                        ),
                        const SizedBox(height: 6),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: (c.battery ?? 0) / 100,
                            minHeight: 6,
                            backgroundColor: pal.line,
                            valueColor: AlwaysStoppedAnimation(pal.accent),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!connected) ...[
                    const SizedBox(height: 12),
                    HairlineButton(label: '立即重连', palette: pal, onPressed: c.manualReconnect),
                  ] else if (c.bleEncrypted) ...[
                    const SizedBox(height: 12),
                    HairlineButton(
                      label: '解除绑定（换手机 / 切其他 App）',
                      palette: pal,
                      onPressed: () async {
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
                      },
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),

            PaperCard(
              pal: pal,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Column(
                children: [
                  InfoRow(label: '整理方式', value: engine, pal: pal, onTap: () => _settings(pal)),
                  InfoRow(
                    label: '离线转写',
                    value: c.asrReady
                        ? '已就绪'
                        : (c.downloadingModels ? '下载中…' : (c.modelError ?? '未安装模型')),
                    valueColor: c.asrReady ? null : pal.accent,
                    pal: pal,
                    onTap: () => _settings(pal),
                  ),
                  InfoRow(
                    label: '声纹',
                    value: voice,
                    valueColor: c.voiceprintMismatch ? pal.accent : null,
                    pal: pal,
                    onTap: c.settings.voiceCheckEnabled && !c.enrollingVoice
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
                        : null,
                  ),
                  InfoRow(
                    label: '新条目通知',
                    value: c.settings.notifyEnabled ? '开' : '关',
                    pal: pal,
                    onTap: () => c.updateSettings(c.settings.copyWith(notifyEnabled: !c.settings.notifyEnabled)),
                  ),
                  InfoRow(
                    label: '平时说话也整理',
                    value: c.settings.passiveEnabled ? '开' : '关',
                    pal: pal,
                    last: true,
                    onTap: () => c.updateSettings(c.settings.copyWith(passiveEnabled: !c.settings.passiveEnabled)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            PaperCard(
              pal: pal,
              onTap: () => setState(() => _slideOpen = !_slideOpen),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text('今天推牌', style: pal.serifStyle(size: 14.5)),
                      const Spacer(),
                      Text('${td.total} 下  ${_slideOpen ? '▾' : '▸'}', style: pal.serifStyle(size: 13.5, color: pal.muted)),
                    ],
                  ),
                  if (_slideOpen) ...[
                    const SizedBox(height: 10),
                    Text('推 ${td.slide} · 旋 ${td.spin} · 轻推 ${td.slideQuiet}', style: pal.typeStyle(size: 11.5)),
                    const SizedBox(height: 4),
                    Text(c.slideMetaText, style: pal.typeStyle(size: 11)),
                    if (c.slideLiveText.isNotEmpty) Text(c.slideLiveText, style: pal.typeStyle(size: 11)),
                    const SizedBox(height: 10),
                    Wrap(spacing: 6, runSpacing: 6, children: [
                      HairlineButton(label: '录入推/旋牌 15s', palette: pal, compact: true,
                          onPressed: c.slideCalibrating ? null : () => c.startSlideCalibration('pos')),
                      HairlineButton(label: '录入干扰 15s', palette: pal, compact: true, secondary: true,
                          onPressed: c.slideCalibrating ? null : () => c.startSlideCalibration('neg')),
                      HairlineButton(label: '重置', palette: pal, compact: true, secondary: true,
                          onPressed: c.slideCalibrating ? null : c.resetSlideModel),
                    ]),
                    const SizedBox(height: 8),
                    ...c.slideDays.entries.take(5).map((e) => Text('${e.key} · ${e.value} 下', style: pal.typeStyle(size: 11, height: 1.6))),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 18),

            Text('诊断（出问题时才需要看）', style: pal.typeStyle(size: 11.5)),
            const SizedBox(height: 6),
            PaperCard(
              pal: pal,
              child: Text(
                '${_audioStats(c)}'
                '收包 ${c.audioPackets} · 丢包 ${c.lostPackets}\n'
                '合包 ${c.audioBundles} · 合计 ${c.bundledFrames} 帧 · 异常 ${c.invalidBundles}\n'
                'Opus 解码 ${c.opusDecodedFrames} 帧${c.opusDecodeErrors > 0 ? ' · 错 ${c.opusDecodeErrors}' : ''}\n'
                '六轴 ${c.imuActive ? '100 Hz' : '未收到'} · 待整理 ${c.pendingCount} 条'
                '${c.opusLastError != null ? '\n解码异常：${c.opusLastError}' : ''}',
                style: pal.typeStyle(size: 11.5, height: 1.8),
              ),
            ),
            const SizedBox(height: 18),
            BigButton(label: '全部设置', pal: pal, outline: true, onPressed: () => _settings(pal)),
            const SizedBox(height: 8),
            Center(child: Text(todayYmd(), style: pal.typeStyle(size: 10.5))),
          ],
        ),
      ),
    );
  }
}
