import 'package:flutter/material.dart';

import '../ble/pendant_controller.dart';
import '../llm/quick_commands.dart';
import '../models/app_models.dart';
import '../theme/paper_theme.dart';

PreferredSizeWidget _bar(PaperPalette pal, String title, {List<Widget>? actions}) => AppBar(
      backgroundColor: pal.paper,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      foregroundColor: pal.ink,
      title: Text(title, style: pal.headStyle(size: 20)),
      actions: actions,
    );

/// 回收站：删掉的条目在这里留 30 天。
class TrashPage extends StatefulWidget {
  const TrashPage({super.key, required this.controller});
  final PendantController controller;

  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  List<TrashedItem>? _items;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await widget.controller.loadTrash();
    if (mounted) setState(() => _items = list);
  }

  Future<void> _emptyAll(PaperPalette pal) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空回收站？'),
        content: Text('这 ${_items?.length ?? 0} 条会被永久删除，找不回来。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('永久删除')),
        ],
      ),
    );
    if (ok != true) return;
    await widget.controller.purgeTrash();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    final items = _items;
    return Scaffold(
      backgroundColor: pal.paper,
      appBar: _bar(pal, '回收站', actions: [
        if (items != null && items.isNotEmpty)
          TextButton(onPressed: () => _emptyAll(pal), child: const Text('清空')),
      ]),
      body: items == null
          ? const Center(child: CircularProgressIndicator())
          : items.isEmpty
              ? Center(
                  child: Text('回收站是空的', style: pal.serifStyle(size: 14, color: pal.muted)),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                  children: [
                    Text(
                      '删掉的条目在这里留 30 天，之后自动清掉。',
                      style: pal.typeStyle(size: 11.5, color: pal.muted),
                    ),
                    const SizedBox(height: 8),
                    for (final t in items)
                      Container(
                        decoration: BoxDecoration(
                          border: Border(bottom: BorderSide(color: pal.line)),
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${kKindLabels[t.item.kind] ?? ''} · ${t.deletedAt} 删除',
                                    style: pal.typeStyle(size: 11, color: pal.muted),
                                  ),
                                  Text(t.item.text, style: pal.serifStyle(size: 14)),
                                ],
                              ),
                            ),
                            TextButton(
                              onPressed: () async {
                                await widget.controller.restoreItem(t.item);
                                await _load();
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context)
                                    ..removeCurrentSnackBar()
                                    ..showSnackBar(const SnackBar(content: Text('已恢复')));
                                }
                              },
                              child: const Text('恢复'),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
    );
  }
}

/// 「可以这样跟饼饼说」：语音命令参考。
class VoiceCommandsPage extends StatelessWidget {
  const VoiceCommandsPage({super.key, required this.controller});
  final PendantController controller;

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    final custom = controller.settings.primaryWakeWord;
    return Scaffold(
      backgroundColor: pal.paper,
      appBar: _bar(pal, '可以这样跟饼饼说'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
        children: [
          Text(
            '先叫「饼饼帮我」或者「$custom」，再说要做的事。只认你自己的声音；删掉的东西进回收站，说「饼饼撤销」就能找回上一步。',
            style: pal.typeStyle(size: 11.5, color: pal.muted, height: 1.5),
          ),
          const SizedBox(height: 10),
          for (final e in kVoiceCommandExamples)
            Container(
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.line))),
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: Text('「${e.say}」', style: pal.serifStyle(size: 14.5, height: 1.4))),
                  const SizedBox(width: 10),
                  Text(e.does, style: pal.typeStyle(size: 11.5, color: pal.accent)),
                ],
              ),
            ),
          const SizedBox(height: 12),
          Text(
            controller.settings.apiConfigured
                ? '完成、归档、删除某一条要靠大模型听懂是哪一条；「撤销」和「删掉刚才那条」不联网也能用。'
                : '还没配置大模型：现在只能用「撤销」和「删掉刚才那条」，其他的话会先存成待整理。',
            style: pal.typeStyle(size: 11.5, color: pal.muted, height: 1.5),
          ),
        ],
      ),
    );
  }
}
