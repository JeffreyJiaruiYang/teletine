import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 开发者模式：给我们自己调试用（「关于 Teletine」里点 5 下标志打开）。
///
/// 打开后才允许通过电脑 adb 导出本机数据库、探测端侧模型，入口在原生的 DevReceiver，
/// 只认 adb（DUMP 权限），手机上的其他 app 调不了。
/// 键名 dev_mode 要和 DevReceiver.isDevMode 里的 flutter.dev_mode 对上。
final devMode = ValueNotifier<bool>(false);

const _key = 'dev_mode';
const _channel = MethodChannel('teletine/dev');

/// 打开开发者模式前给用户看的风险说明
const devModeWarning =
    '开发者模式是给开发调试用的。打开后，连着电脑的 adb 可以把这台手机上 Teletine 的全部数据'
    '（转写、备忘、任务、日记）原样导出，导出的文件不加密。\n\n'
    '· 只在你自己信任的电脑上连接 USB 调试；\n'
    '· 打开期间会在手机里记一份运行日志（连接、电量、崩溃，不含转写内容），关掉时删除；\n'
    '· 导出的文件用完请删除（1 小时后也会自动清理）；\n'
    '· 手机上的其他 app 没法使用这些功能，只有 adb 可以；\n'
    '· 不调试时建议关掉开发者模式，也记得关掉系统的 USB 调试。';

Future<void> loadDevMode() async {
  try {
    devMode.value = (await SharedPreferences.getInstance()).getBool(_key) ?? false;
  } catch (_) {}
}

Future<bool> setDevMode(bool on) async {
  try {
    final ok = await (await SharedPreferences.getInstance()).setBool(_key, on);
    if (!ok) return false;
    devMode.value = on;
    if (on) {
      devLog('—— 开发者模式打开 ——');
    } else {
      try {
        await _channel.invokeMethod<void>('clearExport');
      } catch (_) {}
      await _clearDevLogs();
    }
    return true;
  } catch (_) {
    return false;
  }
}

// ---------------- 开发者模式的持久日志 ----------------
//
// logcat 缓冲区只留最近一小时，断连、闪退过后就查不到了。开发者模式打开时，把 app 里所有
// debugPrint（TeletineLink / TeletineBLE / TeletinePower / TeletineModels …）和 Dart 未捕获错误
// 另存一份到 app 私有目录 files/dev_logs/app.log（原生层的崩溃在同目录 native.log）。
// 只有 adb 能导出：adb shell am broadcast -n com.coilfish.otolith_ring/.DevReceiver
//   -a com.coilfish.otolith_ring.dev.EXPORT_LOGS

const _maxLogBytes = 2 * 1024 * 1024;
Directory? _logDir;
final _pending = <String>[];
Timer? _flushTimer;
bool _flushing = false;

/// main() 里调用一次：接管 debugPrint 和未捕获错误
Future<void> initDevLog() async {
  try {
    // Android 上就是 Context.getFilesDir()，和原生 DevLog 是同一个目录
    _logDir = Directory(p.join((await getApplicationSupportDirectory()).path, 'dev_logs'));
  } catch (_) {
    return;
  }
  final original = debugPrint;
  debugPrint = (String? message, {int? wrapWidth}) {
    original(message, wrapWidth: wrapWidth);
    if (message != null) devLog(message);
  };
  final flutterOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    devLog('Flutter 错误 ${details.exceptionAsString()}\n${details.stack ?? ''}');
    flutterOnError?.call(details);
  };
  final platformOnError = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    devLog('Dart 未捕获错误 $error\n$stack');
    return platformOnError?.call(error, stack) ?? false;
  };
  devLog('—— app 启动 ——');
}

/// 记一行（开发者模式没开就什么都不做）。攒 2 秒写一次，不在每条日志上做 IO。
void devLog(String message) {
  if (!devMode.value || _logDir == null) return;
  final t = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final ms = t.millisecond.toString().padLeft(3, '0');
  _pending.add('${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}.$ms $message');
  _flushTimer ??= Timer(const Duration(seconds: 2), _flush);
}

Future<void> _flush() async {
  _flushTimer = null;
  final dir = _logDir;
  if (dir == null || _flushing || _pending.isEmpty) return;
  _flushing = true;
  final lines = List.of(_pending);
  _pending.clear();
  try {
    await dir.create(recursive: true);
    final f = File(p.join(dir.path, 'app.log'));
    if (await f.exists() && await f.length() > _maxLogBytes) {
      await f.rename(p.join(dir.path, 'app.log.1'));
    }
    await File(f.path).writeAsString('${lines.join('\n')}\n', mode: FileMode.append, flush: true);
  } catch (_) {
  } finally {
    _flushing = false;
    if (_pending.isNotEmpty) _flushTimer ??= Timer(const Duration(seconds: 2), _flush);
  }
}

Future<void> _clearDevLogs() async {
  _pending.clear();
  _flushTimer?.cancel();
  _flushTimer = null;
  try {
    final dir = _logDir;
    if (dir != null && await dir.exists()) await dir.delete(recursive: true);
  } catch (_) {}
}
