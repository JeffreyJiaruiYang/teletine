import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../models/app_models.dart';

/// Google Blobmoji (Apache-2.0) mapping for SenseVoice emotion & sound-event tags.
class BlobBadge {
  const BlobBadge({
    required this.key,
    required this.asset,
    required this.label,
  });

  final String key;
  final String asset;
  final String label;
}

const Map<String, BlobBadge> kEventBlobs = {
  'Laughter': BlobBadge(
    key: 'Laughter',
    asset: 'assets/blobmoji/emoji_u1f602.svg',
    label: '笑声',
  ),
  // 唱歌和放音乐模型分不太清（假声唱歌常常认不出来），合成一类
  'Singing': kMusicBlob,
  'BGM': kMusicBlob,
  'Cat': BlobBadge(
    key: 'Cat',
    asset: 'assets/blobmoji/emoji_u1f431.svg',
    label: '猫叫',
  ),
  'Dog': BlobBadge(key:'Dog', asset:'assets/blobmoji/dog.svg', label:'狗叫'),
  'Applause': BlobBadge(
    key: 'Applause',
    asset: 'assets/blobmoji/emoji_u1f44f.svg',
    label: '掌声',
  ),
  'Crying': BlobBadge(
    key: 'Crying',
    asset: 'assets/blobmoji/emoji_u1f62d.svg',
    label: '哭声',
  ),
  'Cough': BlobBadge(
    key: 'Cough',
    asset: 'assets/blobmoji/emoji_u1f927.svg',
    label: '咳嗽',
  ),
  'Sneeze': BlobBadge(
    key: 'Sneeze',
    asset: 'assets/blobmoji/emoji_u1f927.svg',
    label: '打喷嚏',
  ),
};

const kMusicBlob = BlobBadge(
  key: 'BGM',
  asset: 'assets/blobmoji/emoji_u1f3b5.svg',
  label: '音乐 / 唱歌',
);

/// 唱歌、放音乐时模型猜的语气没有意义（假声常被认成「低落」），不算语气。
bool _musical(TranscriptLine t) => t.event == 'BGM' || t.event == 'Singing';

/// 只给自己说的话标语气；别人的话、唱歌/音乐不标。
BlobBadge? toneBlobForLine(TranscriptLine t) {
  if (!t.me || _musical(t) || (t.dropReason ?? '').isNotEmpty) return null;
  final tone = kEmotionBlobs[t.emotion];
  return tone == null || tone.key == 'NEUTRAL' ? null : tone;
}

const Map<String, BlobBadge> kEmotionBlobs = {
  'HAPPY': BlobBadge(
    key: 'HAPPY',
    asset: 'assets/blobmoji/emoji_u1f60a.svg',
    label: '开心',
  ),
  'SAD': BlobBadge(
    key: 'SAD',
    asset: 'assets/blobmoji/emoji_u1f622.svg',
    label: '低落',
  ),
  'ANGRY': BlobBadge(
    key: 'ANGRY',
    asset: 'assets/blobmoji/emoji_u1f620.svg',
    label: '烦躁',
  ),
  'SURPRISED': BlobBadge(
    key: 'SURPRISED',
    asset: 'assets/blobmoji/emoji_u1f62e.svg',
    label: '惊讶',
  ),
  'NEUTRAL': BlobBadge(
    key: 'NEUTRAL',
    asset: 'assets/blobmoji/emoji_u1f642.svg',
    label: '平静',
  ),
};

/// Picks the most expressive non-default Blobmoji badge for a single utterance.
/// Prefers sound events (Laughter / BGM / Applause / Crying / Cough) over emotion,
/// and omits boring defaults (Speech / NEUTRAL) to keep transcripts clutter-free.
BlobBadge? primaryBlobForLine(TranscriptLine t) {
  final ev = t.event;
  if (ev != null && kEventBlobs.containsKey(ev)) {
    return kEventBlobs[ev];
  }
  return toneBlobForLine(t);
}

/// Group sound events separately from inferred tone. A line may have both.
typedef VoiceTagGroup = ({
  BlobBadge badge,
  List<TranscriptLine> lines,
  bool tone,
});

List<VoiceTagGroup> groupVoiceTags(Iterable<TranscriptLine> lines) {
  final sounds = <BlobBadge, List<TranscriptLine>>{};
  final tones = <BlobBadge, List<TranscriptLine>>{};
  for (final line in lines) {
    if (line.dropReason == '幻听') continue;
    final sound = kEventBlobs[line.event];
    if (sound != null) (sounds[sound] ??= []).add(line);
    final tone = toneBlobForLine(line);
    if (tone != null) (tones[tone] ??= []).add(line);
  }
  List<VoiceTagGroup> sorted(
    Map<BlobBadge, List<TranscriptLine>> map,
    bool tone,
  ) =>
      [for (final e in map.entries) (badge: e.key, lines: e.value, tone: tone)]
        ..sort((a, b) {
          final count = b.lines.length.compareTo(a.lines.length);
          return count != 0 ? count : a.badge.key.compareTo(b.badge.key);
        });
  return [...sorted(tones, true), ...sorted(sounds, false)];
}

class BlobmojiIcon extends StatelessWidget {
  const BlobmojiIcon(this.badge, {super.key, this.size = 18});

  final BlobBadge badge;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: badge.label,
      child: SvgPicture.asset(badge.asset, width: size, height: size),
    );
  }
}

const kSingingChoice = 'SINGING';

/// 改语气用的一排选项。「平静」= 不标语气，界面上就不再显示表情。
class ToneChoices extends StatelessWidget {
  const ToneChoices({
    super.key,
    required this.current,
    required this.onPick,
    this.singing = false,
    this.allowSinging = true,
  });

  final String? current;
  /// 返回情绪 key，或者 [kSingingChoice]
  final ValueChanged<String> onPick;
  final bool singing;
  final bool allowSinging;

  @override
  Widget build(BuildContext context) {
    final now = (current == null || !kEmotionBlobs.containsKey(current)) ? 'NEUTRAL' : current!;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final key in const ['NEUTRAL', 'HAPPY', 'SAD', 'ANGRY', 'SURPRISED'])
          ChoiceChip(
            avatar: BlobmojiIcon(kEmotionBlobs[key]!, size: 18),
            label: Text(key == 'NEUTRAL' ? '平静（不标）' : kEmotionBlobs[key]!.label),
            selected: !singing && key == now,
            showCheckmark: false,
            onSelected: !singing && key == now ? null : (_) => onPick(key),
          ),
        if (allowSinging)
          ChoiceChip(
            avatar: BlobmojiIcon(kMusicBlob, size: 18),
            label: const Text('其实在唱歌'),
            selected: singing,
            showCheckmark: false,
            onSelected: singing ? null : (_) => onPick(kSingingChoice),
          ),
      ],
    );
  }
}
