import 'package:flutter/material.dart';

import '../models/app_models.dart';
import '../theme/paper_theme.dart';

/// 新版界面共用的小部件：纸张风格，但层级更清楚（卡片 + 小标题 + 正文三级）。

const kKindNames = {'task': '任务', 'log': '记录', 'memo': '备忘', 'pending': '待整理'};

/// 一块纸卡片：白底、细线边，可选颗粒（只给主角卡片用）。
class PaperCard extends StatelessWidget {
  const PaperCard({
    super.key,
    required this.pal,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.highlight = false,
    this.grain = false,
    this.onTap,
  });

  final PaperPalette pal;
  final Widget child;
  final EdgeInsets padding;
  final bool highlight;
  final bool grain;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final box = Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: pal.card,
        image: grain
            ? DecorationImage(
                image: AssetImage(pal.grainAsset),
                repeat: ImageRepeat.repeat,
                fit: BoxFit.none,
                opacity: pal.isDark ? 0.6 : 0.7,
              )
            : null,
        border: Border.all(color: highlight ? pal.accent : pal.line, width: highlight ? 1.4 : 1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: child,
    );
    if (onTap == null) return box;
    return GestureDetector(onTap: onTap, behavior: HitTestBehavior.opaque, child: box);
  }
}

/// 小节标题：衬线粗一点 + 打字机数字。
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, required this.pal, this.count, this.trailing});

  final String text;
  final PaperPalette pal;
  final int? count;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(text, style: pal.serifStyle(size: 15, weight: FontWeight.w700)),
          if (count != null) ...[
            const SizedBox(width: 6),
            Text('$count', style: pal.typeStyle(size: 12)),
          ],
          const Spacer(),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// 分类小标签：任务 / 记录 / 备忘 / 待整理。
class KindChip extends StatelessWidget {
  const KindChip(this.kind, {super.key, required this.pal});

  final String kind;
  final PaperPalette pal;

  @override
  Widget build(BuildContext context) {
    final strong = kind == 'task';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: strong ? pal.accent : Colors.transparent,
        border: Border.all(color: pal.accent),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        kKindNames[kind] ?? kind,
        style: pal.typeStyle(size: 11, color: strong ? pal.card : pal.accent, letterSpacing: 0.3),
      ),
    );
  }
}

/// 大按钮（引导、确认用）。
class BigButton extends StatelessWidget {
  const BigButton({super.key, required this.label, required this.pal, this.onPressed, this.outline = false});

  final String label;
  final PaperPalette pal;
  final VoidCallback? onPressed;
  final bool outline;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return GestureDetector(
      onTap: onPressed,
      behavior: HitTestBehavior.opaque,
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: Container(
          height: 50,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: outline ? Colors.transparent : pal.accent,
            border: Border.all(color: pal.accent, width: 1.2),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(label,
              style: pal.serifStyle(size: 15.5, weight: FontWeight.w600, color: outline ? pal.accent : pal.card)),
        ),
      ),
    );
  }
}

/// 一行「标签 …… 值 ›」，设备页用。
class InfoRow extends StatelessWidget {
  const InfoRow({super.key, required this.label, required this.value, required this.pal, this.onTap, this.last = false, this.valueColor});

  final String label;
  final String value;
  final PaperPalette pal;
  final VoidCallback? onTap;
  final bool last;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        decoration: BoxDecoration(border: last ? null : Border(bottom: BorderSide(color: pal.line))),
        child: Row(
          children: [
            Text(label, style: pal.serifStyle(size: 14.5)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '$value${onTap != null ? '  ›' : ''}',
                textAlign: TextAlign.right,
                style: pal.serifStyle(size: 13.5, color: valueColor ?? pal.muted),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String hhmmOf(String time) => time.length >= 16 ? time.substring(11, 16) : time;

/// 任务时间的显示：今天的只显示时刻，其他显示日期。
String whenLabel(RingItem i, {DateTime? now}) {
  final w = i.when;
  if (w == null || w.isEmpty) return i.repeat != null ? (kRepeatLabels[i.repeat] ?? '') : '';
  final today = todayYmd(now ?? DateTime.now());
  final date = w.length >= 10 ? w.substring(0, 10) : w;
  final hasTime = w.length >= 16 && !w.endsWith('T00:00') && !w.contains('T00:00:00');
  final t = hasTime ? w.substring(11, 16) : '';
  if (date == today) return hasTime ? t : '今天';
  if (date.compareTo(today) < 0) {
    final days = DateTime.parse(today).difference(DateTime.parse(date)).inDays;
    return '逾期 $days 天';
  }
  final tomorrow = todayYmd((now ?? DateTime.now()).add(const Duration(days: 1)));
  if (date == tomorrow) return hasTime ? '明天 $t' : '明天';
  return hasTime ? '${date.substring(5)} $t' : date.substring(5);
}

bool isOverdue(RingItem i, {DateTime? now}) {
  final w = i.when;
  if (w == null || w.length < 10 || i.doneNow()) return false;
  return w.substring(0, 10).compareTo(todayYmd(now ?? DateTime.now())) < 0;
}

const _weekNames = ['一', '二', '三', '四', '五', '六', '日'];
String dateHeadline(DateTime d) => '${d.month} 月 ${d.day} 日 · 周${_weekNames[d.weekday - 1]}';
