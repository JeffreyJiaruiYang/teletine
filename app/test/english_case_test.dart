import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/audio/speech_pipeline.dart';

void main() {
  test('SenseVoice 大写英文转正常大小写', () {
    expect(fixEnglishCase('HELLO WORLD'), 'Hello world');
    expect(fixEnglishCase('我今天用了 CHATGPT 和 API'), '我今天用了 chatgpt 和 API');
    expect(fixEnglishCase('I THINK IT IS OK. SEE YOU'), "I think it is OK. See you");
    expect(fixEnglishCase('打开 iPhone'), '打开 iPhone');
    expect(fixEnglishCase("I'M FINE"), "I'm fine");
  });
}
