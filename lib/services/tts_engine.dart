import 'package:flutter_tts/flutter_tts.dart';

/// TTS 引擎抽象層。
///
/// 把 FlutterTts 插件藏在介面後面，單元測試可以注入假引擎，
/// 驗證排隊、替換與打斷行為而不需要真機。
abstract class TtsEngine {
  /// 設定語言、語速與音量。
  Future<void> configure({String? language, double? rate, double? volume});

  /// 朗讀一段文字。實作應在朗讀完成後才結束 Future。
  Future<void> speak(String text);

  /// 立即停止朗讀。
  Future<void> stop();

  /// 停止並釋放資源。
  Future<void> dispose();

  /// 目前是否正在朗讀。
  bool get isSpeaking;
}

/// 基於 flutter_tts 的正式實作。
class FlutterTtsEngine implements TtsEngine {
  final FlutterTts _tts;
  bool _speaking = false;

  FlutterTtsEngine([FlutterTts? tts]) : _tts = tts ?? FlutterTts() {
    _tts.setStartHandler(() => _speaking = true);
    _tts.setCompletionHandler(() => _speaking = false);
    _tts.setCancelHandler(() => _speaking = false);
    _tts.setErrorHandler((_) => _speaking = false);
  }

  @override
  bool get isSpeaking => _speaking;

  @override
  Future<void> configure({String? language, double? rate, double? volume}) async {
    try {
      if (language != null) await _tts.setLanguage(language);
      if (rate != null) await _tts.setSpeechRate(rate);
      if (volume != null) await _tts.setVolume(volume);
      // 讓 speak() 等到朗讀結束才返回，才能正確管理佇列。
      await _tts.awaitSpeakCompletion(true);
    } catch (_) {
      // 部分平台不支援某些設定，忽略即可。
    }
  }

  @override
  Future<void> speak(String text) async {
    _speaking = true;
    try {
      await _tts.speak(text);
    } finally {
      // awaitSpeakCompletion 未生效時（部分平台），由 handler 更新狀態。
      if (!_speaking) {
        // 已由 completion handler 設回 false。
      }
    }
  }

  @override
  Future<void> stop() async {
    _speaking = false;
    try {
      await _tts.stop();
    } catch (_) {}
  }

  @override
  Future<void> dispose() async {
    await stop();
  }
}
