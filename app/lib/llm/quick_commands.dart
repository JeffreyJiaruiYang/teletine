/// 不用大模型也能听懂的几句话：撤销、删掉刚才那条。
/// 断网或没配 API 时照样能用；别的命令交给大模型。
enum QuickCommand { undo, deleteLast }

final _punct = RegExp(r'[\s，,。.！!？?、~～…]+');
final _undo = RegExp(
  r'^(?:请)?(?:帮我)?(?:撤销|撤回|取消)(?:一下)?(?:刚才|刚刚|上一步|上一条|那条)?(?:的)?(?:操作)?(?:吧)?$',
);
final _deleteLast = RegExp(
  r'^(?:请)?(?:帮我)?(?:把)?(?:刚才|刚刚)(?:那条|那一条|记的那?条?|说的那?条?)?(?:给我)?(?:删掉|删了|删除|去掉|不要了)(?:吧)?$'
  r'|^(?:请)?(?:帮我)?(?:删掉|删了|删除)(?:刚才|刚刚)(?:那条|那一条|记的那?条?|说的那?条?)?(?:吧)?$',
);

QuickCommand? parseQuickCommand(String said) {
  final t = said.replaceAll(_punct, '');
  if (t.isEmpty || t.length > 16) return null;
  if (_undo.hasMatch(t)) return QuickCommand.undo;
  if (_deleteLast.hasMatch(t)) return QuickCommand.deleteLast;
  return null;
}

/// 「可以这样跟饼饼说」：设置页和饼饼偶尔教一句共用。
const kVoiceCommandExamples = <({String say, String does})>[
  (say: '饼饼帮我记一下，明天下午三点去银行', does: '建一条任务'),
  (say: '饼饼帮我记一下，今天跑了五公里', does: '写一条记录'),
  (say: '饼饼帮我记一下，Wi-Fi 密码是……', does: '存一条备忘'),
  (say: '饼饼帮我把银行那件事标成完成', does: '完成任务'),
  (say: '饼饼帮我把 Wi-Fi 那条备忘归档', does: '归档备忘'),
  (say: '饼饼帮我把刚才那条删了', does: '删除（进回收站）'),
  (say: '饼饼撤销', does: '撤回上一步'),
  (say: '饼饼帮我把银行改到周五', does: '修改刚记的'),
];
