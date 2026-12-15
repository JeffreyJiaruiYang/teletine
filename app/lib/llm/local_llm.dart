import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../models/app_models.dart';

/// 模型档位。small = 手机端小模型（AI Core / Qwen 0.6B / 苹果本地模型），
/// 只做分类、打标签、短概括，不做自动完成任务这类需要判断力的事；
/// strong = 用户自己的电脑或云端大模型。
enum LlmTier { small, strong }

class LlmTurn {
  const LlmTurn(this.isUser, this.text);
  final bool isUser;
  final String text;
}

/// 统一的模型接口。每个后端（AI Core、Qwen、苹果本地模型、OpenAI 兼容接口……）
/// 只需要实现这几个方法；整理、搜索、对话的逻辑不关心背后是谁。
///
/// 原生端的契约同样只有三件事：status / ensure / generate。
/// 将来 iOS 或国产厂商的端侧模型，只要在原生层实现这三个方法即可接入。
abstract interface class LocalLlm {
  /// 稳定的标识：aicore | api | （将来）qwen | apple ……
  String get id;

  /// 给用户看的名字，例如「端侧 AI Core」。
  String get label;

  LlmTier get tier;

  /// 是否完全在手机上运行（文字不出手机）。
  bool get onDevice;

  /// available | downloadable | downloading | unavailable。出错一律视为 unavailable。
  Future<String> status({Duration timeout});

  /// 准备模型（需要时下载 / 加载），返回准备后的状态。
  Future<String> ensure();

  /// 单轮生成。返回模型原始文字（已去掉 <think> 段）。
  /// [json] 为 true 时，后端会尽量约束输出为 JSON（能做到的后端才做）。
  Future<String> generate(
    String prompt, {
    double temperature,
    bool json,
    Duration timeout,
  });

  /// 多轮对话。历史保留多少轮由后端按自己的上下文预算决定。
  Future<String> chat({
    required String system,
    required List<LlmTurn> history,
    required String user,
    double temperature,
    Duration timeout,
  });
}

String stripThink(String s) =>
    s.replaceAll(RegExp(r'<think>[\s\S]*?</think>', multiLine: true), '').trim();

/// 按设置选出当前的整理引擎；未配置时为 null。
LocalLlm? llmFor(AppSettings s) {
  if (s.isAiCore) return const AiCoreLlm();
  if (s.apiConfigured) return OpenAiCompatLlm(s);
  return null;
}

// ---------------------------------------------------------------------------
// 安卓 AI Core（端侧 Gemini Nano），原生实现见 MainActivity.kt
// ---------------------------------------------------------------------------
class AiCoreLlm implements LocalLlm {
  const AiCoreLlm({this.channel = const MethodChannel('teletine/aicore')});
  final MethodChannel channel;

  @override
  String get id => 'aicore';
  @override
  String get label => '端侧 AI Core';
  @override
  LlmTier get tier => LlmTier.small;
  @override
  bool get onDevice => true;

  @override
  Future<String> status({Duration timeout = const Duration(seconds: 6)}) async {
    try {
      return await channel.invokeMethod<String>('status').timeout(timeout) ?? 'unavailable';
    } catch (_) {
      return 'unavailable';
    }
  }

  @override
  Future<String> ensure() async =>
      await channel.invokeMethod<String>('ensure') ?? 'unavailable';

  @override
  Future<String> generate(
    String prompt, {
    double temperature = 0.2,
    bool json = false,
    Duration timeout = const Duration(seconds: 90),
  }) async {
    final out = await channel
        .invokeMethod<String>('generate', {'prompt': prompt, 'temperature': temperature})
        .timeout(timeout);
    return stripThink(out ?? '');
  }

  /// 端侧小模型上下文短：只带最近 2 轮，拼成一段提示词。
  @override
  Future<String> chat({
    required String system,
    required List<LlmTurn> history,
    required String user,
    double temperature = 0.25,
    Duration timeout = const Duration(seconds: 90),
  }) {
    final recent = history.length > 2 ? history.sublist(history.length - 2) : history;
    final conv = StringBuffer(system);
    if (recent.isNotEmpty) {
      conv.writeln('\n\n--- 最近对话 ---');
      for (final m in recent) {
        conv.writeln('${m.isUser ? '用户' : '助手'}：${m.text}');
      }
    }
    conv.writeln('\n用户：$user\n助手：');
    return generate(conv.toString(), temperature: temperature, timeout: timeout);
  }
}

// ---------------------------------------------------------------------------
// OpenAI 兼容接口：用户自己的电脑（LM Studio）或云端 API
// ---------------------------------------------------------------------------
class OpenAiCompatLlm implements LocalLlm {
  OpenAiCompatLlm(this.settings);
  final AppSettings settings;

  @override
  String get id => 'api';
  @override
  String get label => settings.shortModelLabel;
  @override
  LlmTier get tier => LlmTier.strong;
  @override
  bool get onDevice => false;

  String get _base => settings.apiBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (settings.apiKey.trim().isNotEmpty)
          'Authorization': 'Bearer ${settings.apiKey.trim()}',
      };

  void _checkSafe() {
    if (!isSafeApiUrl(_base)) {
      throw Exception('为保障传输安全，公网 API 必须使用 https://（TLS 加密）；仅本机或局域网允许 http://');
    }
  }

  @override
  Future<String> status({Duration timeout = const Duration(seconds: 6)}) async =>
      settings.apiConfigured && isSafeApiUrl(_base) ? 'available' : 'unavailable';

  /// 连一下 /models 看接口通不通。
  @override
  Future<String> ensure() async {
    try {
      final r = await http
          .get(Uri.parse('$_base/models'), headers: _headers)
          .timeout(const Duration(seconds: 8));
      return r.statusCode >= 200 && r.statusCode < 300 ? 'available' : 'unavailable';
    } catch (_) {
      return 'unavailable';
    }
  }

  Future<String> _post(List<Map<String, String>> messages, double temperature,
      {required bool json, required Duration timeout}) async {
    _checkSafe();
    final uri = Uri.parse('$_base/chat/completions');
    Future<http.Response> send(bool withJsonFormat) => http
        .post(
          uri,
          headers: _headers,
          body: jsonEncode({
            'model': settings.apiModel.trim(),
            'temperature': temperature,
            if (withJsonFormat) 'response_format': {'type': 'json_object'},
            'messages': messages,
          }),
        )
        .timeout(timeout);

    var resp = await send(json);
    // LM Studio 等本地服务不认 response_format=json_object 时会回 400
    if (json && resp.statusCode == 400) resp = await send(false);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw Exception('HTTP ${resp.statusCode}: ${utf8.decode(resp.bodyBytes)}');
    }
    final data = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    return stripThink(
      ((data['choices'] as List).first as Map)['message']['content'] as String,
    );
  }

  @override
  Future<String> generate(
    String prompt, {
    double temperature = 0.2,
    bool json = false,
    Duration timeout = const Duration(seconds: 120),
  }) =>
      _post([
        {'role': 'user', 'content': prompt},
      ], temperature, json: json, timeout: timeout);

  /// 大模型上下文长：带最近 8 轮。
  @override
  Future<String> chat({
    required String system,
    required List<LlmTurn> history,
    required String user,
    double temperature = 0.35,
    Duration timeout = const Duration(seconds: 120),
  }) {
    final recent = history.length > 8 ? history.sublist(history.length - 8) : history;
    return _post([
      {'role': 'system', 'content': system},
      for (final m in recent) {'role': m.isUser ? 'user' : 'assistant', 'content': m.text},
      {'role': 'user', 'content': user},
    ], temperature, json: false, timeout: timeout);
  }
}
