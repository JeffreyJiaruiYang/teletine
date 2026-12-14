import 'companion.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ble/pendant_controller.dart';
import '../models/app_models.dart';
import '../theme/paper_theme.dart';
import 'common.dart';
import 'settings_sheet.dart';

/// 第一次打开的引导：连吊坠（顺便装好离线转写）→ 选整理方式 → 试说一句。
class OnboardingFlow extends StatefulWidget {
  const OnboardingFlow({super.key, required this.controller, required this.onDone});

  final PendantController controller;
  final VoidCallback onDone;

  @override
  State<OnboardingFlow> createState() => _OnboardingFlowState();
}

class _OnboardingFlowState extends State<OnboardingFlow> {
  int _step = 1;
  String? _aiCore; // available / downloadable / downloading / unavailable / null = 还在查
  String _engine = 'none';
  int? _baselineMaxId;
  RingItem? _caught;

  PendantController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    _checkAiCore();
    _engine = c.settings.isAiCore ? 'aicore' : (c.settings.apiConfigured ? 'api' : 'none');
  }

  Future<void> _checkAiCore() async {
    try {
      final s = await const MethodChannel('teletine/aicore').invokeMethod<String>('status');
      if (!mounted) return;
      setState(() {
        _aiCore = s;
        if (s != 'unavailable' && !c.settings.apiConfigured) _engine = 'aicore';
      });
    } catch (_) {
      if (mounted) setState(() => _aiCore = 'unavailable');
    }
  }

  void _changed() {
    if (!mounted) return;
    if (_step == 3 && _baselineMaxId != null && _caught == null) {
      final fresh = c.items.where((i) => i.id > _baselineMaxId!).toList();
      if (fresh.isNotEmpty) _caught = fresh.last;
    }
    setState(() {});
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    super.dispose();
  }

  Future<void> _applyEngine() async {
    if (_engine == 'aicore') {
      await c.updateSettings(c.settings.copyWith(apiBaseUrl: 'aicore'));
    } else if (_engine == 'none' && c.settings.isAiCore) {
      await c.updateSettings(c.settings.copyWith(apiBaseUrl: ''));
    }
  }

  void _next() async {
    if (_step == 2) await _applyEngine();
    if (_step == 2) {
      _baselineMaxId = c.items.fold<int>(0, (m, i) => i.id > m ? i.id : m);
    }
    setState(() => _step += 1);
  }

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    return Scaffold(
      backgroundColor: pal.paper,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: List.generate(3, (i) => Expanded(
                      child: Container(
                        height: 3,
                        margin: EdgeInsets.only(right: i < 2 ? 6 : 0),
                        color: i < _step ? pal.accent : pal.line,
                      ),
                    )),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Text('第 $_step 步 / 共 3 步', style: pal.typeStyle(size: 11.5)),
                  const Spacer(),
                  GestureDetector(
                    onTap: widget.onDone,
                    behavior: HitTestBehavior.opaque,
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Text('跳过', style: pal.serifStyle(size: 13.5, color: pal.muted)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Expanded(child: _step == 1 ? _connect(pal) : (_step == 2 ? _choose(pal) : _tryIt(pal))),
            ],
          ),
        ),
      ),
    );
  }

  // ---------- 第 1 步：连吊坠 + 离线转写模型 ----------
  Widget _connect(PaperPalette pal) {
    final connected = c.linkState == 'connected';
    final prog = c.downloadProgress;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('连接你的吊坠', style: pal.headStyle(size: 28)),
        const SizedBox(height: 8),
        Text('打开吊坠开关，放在手机旁边。', style: pal.serifStyle(size: 15, color: pal.muted)),
        const Spacer(),
        Flexible(flex:4,child:Friend(pose:connected?'done':'listen',size:170)),
        const Spacer(),
        PaperCard(
          pal: pal,
          child: Row(
            children: [
              Container(width: 9, height: 9, decoration: BoxDecoration(shape: BoxShape.circle, color: connected ? pal.accent : pal.line)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  connected
                      ? '已连接 ${c.deviceName ?? 'Teletine'}${c.battery != null ? ' · 电量 ${c.battery}%' : ''}'
                      : '正在找吊坠…',
                  style: pal.serifStyle(size: 14.5),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        PaperCard(
          pal: pal,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  c.asrReady
                      ? '离线转写已就绪，声音只留在手机上'
                      : c.downloadingModels && prog != null
                          ? '正在下载离线转写模型：${((prog.fraction ?? 0) * 100).round()}%'
                          : networkEnabled ? '还需要下载离线转写模型（约 250 MB，建议连 Wi-Fi）' : '离线版请通过 USB 导入转写模型',
                  style: pal.serifStyle(size: 13.5, color: c.asrReady ? pal.muted : pal.ink),
                ),
              ),
              if (networkEnabled && !c.asrReady && !c.downloadingModels)
                HairlineButton(label: '下载', palette: pal, compact: true, onPressed: c.downloadOfflineModels),
            ],
          ),
        ),
        const SizedBox(height: 16),
        BigButton(label: connected ? '下一步' : '先不连，下一步', pal: pal, outline: !connected, onPressed: _next),
      ],
    );
  }

  // ---------- 第 2 步：选整理方式 ----------
  Widget _choose(PaperPalette pal) {
    final aiOk = _aiCore != null && _aiCore != 'unavailable';
    final options = [
      if (aiOk)
        ('aicore', '手机自带 AI Core', '检测到 · 推荐', '离线、免费、约 2 秒。分类很准，时间偶尔要你改一下。'),
      if (networkEnabled) ('api', '我自己的 API / 电脑', c.settings.apiConfigured && !c.settings.isAiCore ? '已配置' : '',
          'DeepSeek、通义，或家里电脑的 LM Studio。最准，还能写日记。'),
      ('none', '先不用', '', '说的话先原样存成「待整理」，以后再整理。'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('说的话由谁来整理？', style: pal.headStyle(size: 28)),
        const SizedBox(height: 8),
        Text('整理 = 把你说的话分成任务、记录、备忘，算出时间。声音始终只在手机上，只有文字会交给它。',
            style: pal.serifStyle(size: 14.5, color: pal.muted)),
        const SizedBox(height: 16),
        if (_aiCore == null)
          Padding(padding: const EdgeInsets.only(bottom: 10), child: Text('正在检测手机自带的 AI…', style: pal.typeStyle(size: 11.5))),
        for (final o in options) ...[
          PaperCard(
            pal: pal,
            highlight: _engine == o.$1,
            onTap: () {
              setState(() => _engine = o.$1);
              if (o.$1 == 'api') {
                showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => SettingsSheet(controller: c, palette: pal),
                );
              }
            },
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Text(o.$2, style: pal.serifStyle(size: 15, weight: FontWeight.w600)),
                  const SizedBox(width: 8),
                  if (o.$3.isNotEmpty) Text(o.$3, style: pal.typeStyle(size: 11, color: pal.accent)),
                ]),
                const SizedBox(height: 4),
                Text(o.$4, style: pal.serifStyle(size: 13, color: pal.muted)),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
        const Spacer(),
        BigButton(label: '下一步', pal: pal, onPressed: _next),
      ],
    );
  }

  // ---------- 第 3 步：试说一句 ----------
  Widget _tryIt(PaperPalette pal) {
    final h = c.heard;
    final caught = _caught;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('试着对吊坠说一句', style: pal.headStyle(size: 28)),
        const SizedBox(height: 14),
        PaperCard(
          pal: pal,
          grain: true,
          child: Text('「欧米欧米，提醒我明天下午三点去银行」', style: pal.serifStyle(size: 17, height: 1.6)),
        ),
        const Spacer(),
        if (caught == null)
          Center(
            child: Text(
              h.isDefault ? '正在听…' : (h.busy ? '听到了：${h.text} · 整理中…' : h.text),
              textAlign: TextAlign.center,
              style: pal.serifStyle(size: 14.5, color: pal.muted),
            ),
          )
        else ...[
          Text('它变成了：', style: pal.typeStyle(size: 11.5)),
          const SizedBox(height: 6),
          PaperCard(
            pal: pal,
            highlight: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  KindChip(caught.kind, pal: pal),
                  const SizedBox(width: 8),
                  Text(whenLabel(caught), style: pal.typeStyle(size: 12, color: pal.accent)),
                ]),
                const SizedBox(height: 6),
                Text(caught.text, style: pal.serifStyle(size: 18, weight: FontWeight.w600)),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text('说错了随时可以点开改。', style: pal.serifStyle(size: 13.5, color: pal.muted)),
        ],
        const Spacer(),
        BigButton(label: caught == null ? '先跳过，开始使用' : '开始使用', pal: pal, outline: caught == null, onPressed: widget.onDone),
      ],
    );
  }
}

/// 第一次打开先走引导，之后进入原来的主界面（HomeScreen）。
class OnboardingGate extends StatefulWidget {
  const OnboardingGate({super.key, required this.controller, required this.child});

  final PendantController controller;
  final Widget child;

  @override
  State<OnboardingGate> createState() => _OnboardingGateState();
}

class _OnboardingGateState extends State<OnboardingGate> {
  static const _key = 'onboarded_v1';
  bool? _done;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => _done = p.getBool(_key) ?? false);
    });
  }

  Future<void> _finish() async {
    (await SharedPreferences.getInstance()).setBool(_key, true);
    if (mounted) setState(() => _done = true);
  }

  @override
  Widget build(BuildContext context) {
    if (_done == null) return Scaffold(backgroundColor: PaperPalette.of(context).paper);
    if (_done == false) return OnboardingFlow(controller: widget.controller, onDone: _finish);
    return widget.child;
  }
}
