import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// 模型清单的守门测试：只允许官方来源；打包进 APK 的模型必须和清单的指纹一致。
void main() {
  final manifest = jsonDecode(File('assets/model_manifest.json').readAsStringSync()) as Map;
  final models = [for (final m in manifest['models'] as List) Map<String, dynamic>.from(m as Map)];

  test('所有模型都来自 GitHub k2-fsa/sherpa-onnx 官方 Releases', () {
    for (final m in models) {
      final url = (m['source'] as Map)['url'] as String;
      expect(url, startsWith('https://github.com/k2-fsa/sherpa-onnx/releases/download/'),
          reason: m['id'] as String);
    }
    expect(File('lib/audio/model_manager.dart').readAsStringSync(), isNot(contains('mirror')));
  });

  test('每项都有 64 位 SHA-256 和大小，路径不重复', () {
    final paths = <String>{};
    for (final m in models) {
      expect(m['sha256'], matches(RegExp(r'^[0-9a-f]{64}$')), reason: m['id'] as String);
      expect(m['size'], greaterThan(0));
      expect(paths.add(m['path'] as String), isTrue, reason: '重复的 ${m['path']}');
    }
  });

  test('打包进 APK 的模型和清单的指纹一致', () {
    for (final m in models.where((m) => m['delivery'] == 'bundled')) {
      final bytes = File(m['asset'] as String).readAsBytesSync();
      expect(bytes.length, m['size'], reason: m['asset'] as String);
      expect(sha256.convert(bytes).toString(), m['sha256'], reason: m['asset'] as String);
    }
  });
}
