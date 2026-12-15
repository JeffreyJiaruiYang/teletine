import 'companion.dart';

import 'package:flutter/material.dart';

import '../models/app_models.dart';
import '../theme/paper_theme.dart';

/// Editorial item editor & provenance drawer (replaces `.edit` in `index.html`).
class ItemEditorSheet extends StatefulWidget {
  const ItemEditorSheet({
    super.key,
    required this.item,
    required this.palette,
    required this.onSave,
    this.linkedLog,
    this.linkedTaskTitle,
    this.onUndoDone,
    this.onSaveLinkedLog,
  });

  final RingItem item;
  final PaperPalette palette;
  final RingItem? linkedLog;
  final String? linkedTaskTitle;
  final Future<void> Function()? onUndoDone;
  final Future<void> Function(String text)? onSaveLinkedLog;
  final Future<void> Function(
    String text,
    String kind,
    String? when,
    String? repeat,
  )
  onSave;

  @override
  State<ItemEditorSheet> createState() => _ItemEditorSheetState();
}

class _ItemEditorSheetState extends State<ItemEditorSheet> {
  late final TextEditingController _textCtrl;
  late final TextEditingController _whenCtrl;
  TextEditingController? _linkedLogCtrl;
  late String _kind;
  late String _repeat;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _textCtrl = TextEditingController(text: widget.item.text);
    _whenCtrl = TextEditingController(text: widget.item.when ?? '');
    if (widget.linkedLog != null) {
      _linkedLogCtrl = TextEditingController(text: widget.linkedLog!.text);
    }
    _kind =
        (widget.item.kind == 'task' ||
            widget.item.kind == 'log' ||
            widget.item.kind == 'memo')
        ? widget.item.kind
        : 'memo';
    _repeat = widget.item.repeat ?? '';
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    _whenCtrl.dispose();
    _linkedLogCtrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.palette;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
      child: PaperGrainSurface(
        palette: pal,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 14, 16, 16 + bottomInset),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          const Friend(pose: 'think', size: 57),
                          const SizedBox(width: 6),
                          Text('改一改', style: pal.headStyle(size: 20)),
                        ],
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: Icon(Icons.close_rounded, color: pal.muted),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _textCtrl,
                    maxLines: 3,
                    minLines: 2,
                    style: pal.serifStyle(size: 17, weight: FontWeight.w600),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: pal.paper,
                      contentPadding: const EdgeInsets.all(16),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none,
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide(color: pal.accent),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  // Kind selector row
                  Row(
                    children: [
                      for (final entry in const [
                        ('task', '任务'),
                        ('log', '记录'),
                        ('memo', '备忘'),
                      ])
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: GestureDetector(
                              onTap: () => setState(() => _kind = entry.$1),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 13,
                                ),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: _kind == entry.$1
                                      ? pal.accent
                                      : pal.paper,
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: Text(
                                  entry.$2,
                                  style: pal.typeStyle(
                                    size: 14,
                                    weight: FontWeight.w700,
                                    color: _kind == entry.$1
                                        ? pal.card
                                        : pal.muted,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (_kind == 'task') ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final entry in const [
                          ('', '一次性'),
                          ('daily', '每天'),
                          ('weekdays', '工作日'),
                          ('weekly', '每周'),
                          ('monthly', '每月'),
                        ])
                          GestureDetector(
                            onTap: () => setState(() => _repeat = entry.$1),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 9,
                              ),
                              decoration: BoxDecoration(
                                color: _repeat == entry.$1
                                    ? pal.accent
                                    : pal.paper,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Text(
                                entry.$2,
                                style: pal.typeStyle(
                                  size: 13,
                                  weight: FontWeight.w700,
                                  color: _repeat == entry.$1
                                      ? pal.card
                                      : pal.muted,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _whenCtrl,
                      style: pal.typeStyle(size: 12.5, color: pal.ink),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: true,
                        fillColor: pal.paper,
                        hintText: '时间（可选，如 2026-12-15 或 2026-12-15T15:00）',
                        hintStyle: pal.typeStyle(size: 11, color: pal.muted),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 9,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: BorderSide(color: pal.accent),
                        ),
                      ),
                    ),
                  ],
                  // Linked completion note editor + 1-tap lossless Undo
                  if (_linkedLogCtrl != null || widget.onUndoDone != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: pal.accentSoft.withValues(alpha: 0.55),
                        border: Border.all(color: pal.accent.withValues(alpha: 0.35)),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.task_alt_rounded, size: 15, color: pal.accent),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  widget.linkedTaskTitle != null
                                      ? '关联已完成任务：${widget.linkedTaskTitle}'
                                      : '已完成${widget.item.doneAt != null ? ' · ${widget.item.doneAt}' : ''}',
                                  style: pal.typeStyle(size: 11.5, color: pal.accent, weight: FontWeight.w700),
                                ),
                              ),
                            ],
                          ),
                          if (_linkedLogCtrl != null) ...[
                            const SizedBox(height: 8),
                            Text('完成记录（可修改保存）', style: pal.typeStyle(size: 10.5, color: pal.muted)),
                            const SizedBox(height: 4),
                            TextField(
                              controller: _linkedLogCtrl,
                              maxLines: 2,
                              minLines: 1,
                              style: pal.serifStyle(size: 13.5),
                              decoration: InputDecoration(
                                isDense: true,
                                filled: true,
                                fillColor: pal.paper,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                            ),
                          ],
                          if (widget.onUndoDone != null) ...[
                            const SizedBox(height: 8),
                            HairlineButton(
                              label: '撤回完成状态（恢复待办并保留原记录）',
                              palette: pal,
                              secondary: true,
                              onPressed: _saving
                                  ? null
                                  : () async {
                                      setState(() => _saving = true);
                                      await widget.onUndoDone!();
                                      if (context.mounted) Navigator.pop(context);
                                    },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  // Traceable provenance: original spoken words + edit history
                  if (widget.item.said.isNotEmpty ||
                      widget.item.history.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: pal.paper.withValues(alpha: 0.7),
                        border: Border.all(color: pal.line),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (widget.item.said.isNotEmpty)
                            Text(
                              '原话：${widget.item.said.join(' / ')}',
                              style: pal.typeStyle(size: 11, height: 1.45),
                            ),
                          for (final h in widget.item.history)
                            Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: Text(
                                '${h['at'] ?? ''}${h['by'] == '手动' ? ' 手动改' : ''} 之前：${h['text'] ?? ''}',
                                style: pal.typeStyle(size: 10.5, height: 1.4),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: HairlineButton(
                          label: '取消',
                          palette: pal,
                          secondary: true,
                          onPressed: () => Navigator.pop(context),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: HairlineButton(
                          label: _saving ? '保存中…' : '保存修改',
                          palette: pal,
                          filled: true,
                          onPressed: _saving
                              ? null
                              : () async {
                                  setState(() => _saving = true);
                                  await widget.onSave(
                                    _textCtrl.text,
                                    _kind,
                                    _whenCtrl.text,
                                    _repeat,
                                  );
                                  if (_linkedLogCtrl != null &&
                                      widget.onSaveLinkedLog != null) {
                                    await widget.onSaveLinkedLog!(
                                      _linkedLogCtrl!.text,
                                    );
                                  }
                                  if (context.mounted) Navigator.pop(context);
                                },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
