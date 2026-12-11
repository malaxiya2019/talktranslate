import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:talktranslate/services/translation_pipeline.dart';
import 'package:talktranslate/services/tts_engine.dart';

/// 可控的假 TTS：speak() 會停住，直到測試呼叫 finishCurrent()。
class FakeTtsEngine implements TtsEngine {
  final List<String> spoken = [];
  final List<String?> languages = [];
  final List<Completer<void>> _running = [];

  int stopCalls = 0;
  int disposeCalls = 0;

  @override
  bool get isSpeaking => _running.isNotEmpty;

  @override
  Future<void> configure({
    String? language,
    double? rate,
    double? volume,
  }) async {
    languages.add(language);
  }

  @override
  Future<void> speak(String text) {
    spoken.add(text);
    final completer = Completer<void>();
    _running.add(completer);
    return completer.future;
  }

  void finishCurrent() {
    if (_running.isNotEmpty) {
      _running.removeAt(0).complete();
    }
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    while (_running.isNotEmpty) {
      _running.removeAt(0).complete();
    }
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    await stop();
  }
}

void main() {
  group('TranslationPipeline TTS 佇列', () {
    test('朗讀中只保留最新一段待播，避免積壓', () async {
      final tts = FakeTtsEngine();
      final pipeline = TranslationPipeline(tts: tts);

      final first = pipeline.speak('第一句', lang: 'en-US');
      await Future<void>.delayed(Duration.zero);
      expect(tts.spoken, ['第一句']);

      unawaited(pipeline.speak('第二句'));
      unawaited(pipeline.speak('第三句'));

      tts.finishCurrent();
      await Future<void>.delayed(Duration.zero);

      // 第二句被第三句覆蓋，不會排隊播放。
      expect(tts.spoken, ['第一句', '第三句']);
      expect(tts.isSpeaking, isTrue);

      tts.finishCurrent();
      await first;
      expect(tts.spoken, ['第一句', '第三句']);

      pipeline.dispose();
    });

    test('interruptSpeaking 立即停止並清空待播', () async {
      final tts = FakeTtsEngine();
      final pipeline = TranslationPipeline(tts: tts);

      final first = pipeline.speak('第一句');
      await Future<void>.delayed(Duration.zero);
      unawaited(pipeline.speak('第二句'));

      await pipeline.interruptSpeaking();
      await first;

      expect(tts.stopCalls, 1);
      expect(tts.spoken, ['第一句']);
      expect(pipeline.isSpeaking, isFalse);

      pipeline.dispose();
    });

    test('關閉 TTS 時不朗讀', () async {
      final tts = FakeTtsEngine();
      final pipeline = TranslationPipeline(tts: tts);

      pipeline.setTtsEnabled(false);
      await pipeline.speak('不該出聲');

      expect(tts.spoken, isEmpty);

      pipeline.dispose();
    });

    test('使用指定語言朗讀', () async {
      final tts = FakeTtsEngine();
      final pipeline = TranslationPipeline(tts: tts);

      unawaited(pipeline.speak('こんにちは', lang: 'ja-JP'));
      await Future<void>.delayed(Duration.zero);
      expect(tts.languages.last, 'ja-JP');

      tts.finishCurrent();
      pipeline.dispose();
    });
  });
}
