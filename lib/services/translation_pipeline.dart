import 'dart:async';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import '../models/language.dart';
import 'translation_service.dart';
import 'engine_config_service.dart';
import 'tts_engine.dart';

/// 翻译结果
class TranslationResult {
  final String original;
  final String translated;
  final String sourceLang;
  final String targetLang;

  /// true 表示串流中的中間結果，false 表示最終譯文。
  final bool isPartial;

  const TranslationResult({
    required this.original,
    required this.translated,
    required this.sourceLang,
    required this.targetLang,
    this.isPartial = false,
  });
}

/// 统一管道: STT → Translate → TTS
///
/// 职责：
///   - 语音识别（STT）
///   - AI 翻译（多引擎自动回退）
///   - 语音朗读（TTS）
///
/// 输出：Stream<TranslationResult>
class TranslationPipeline {
  final TranslationService _translator;
  final TtsEngine _tts;

  stt.SpeechToText? _speech;
  bool _running = false;

  String _myLang = 'zh-CN';
  String _peerLang = 'en-US';
  bool _ttsEnabled = true;

  /// 是否允許語音打斷目前朗讀。
  bool bargeInEnabled = true;

  String? _pendingSpeech;
  String? _pendingSpeechLang;
  bool _speakLoopRunning = false;

  /// 最近一次朗讀的內容，用於粗略偵測 TTS 回聲被 STT 再次收音。
  String _lastSpoken = '';

  /// 本端语音识别结果回调 (text, translated)
  void Function(String text, String translated)? onMySpeech;

  /// 串流中間結果回調 (text, partialTranslated)，用於即時更新本地字幕。
  void Function(String text, String translated)? onMySpeechPartial;

  final _resultCtl = StreamController<TranslationResult>.broadcast();
  Stream<TranslationResult> get onResult => _resultCtl.stream;

  TranslationPipeline({
    EngineConfigService? config,
    TtsEngine? tts,
    TranslationService? translator,
  }) : _translator = translator ?? TranslationService(config: config),
       _tts = tts ?? FlutterTtsEngine() {
    _initTts();
  }

  // ── 配置 ──

  /// 设置 DeepSeek API Key（兼容旧接口）
  Future<void> setApiKey(String key) => _translator.setApiKey(key);

  /// 设置引擎优先级列表
  void setEnginePriority(List<TranslationEngine> engines) {
    _translator.setEnginePriority(engines);
  }

  void setLanguages(String my, String peer) {
    _myLang = my;
    _peerLang = peer;
  }

  void setTtsEnabled(bool v) => _ttsEnabled = v;

  /// 当前待重试的失败翻译条目数
  int get pendingRetryCount => _translator.pendingRetryCount;

  /// 重试所有失败的翻译
  Future<int> retryFailed() => _translator.retryFailed();

  /// 重试成功的回调
  void Function(RetryEntry entry, String translated)? get onRetrySuccess =>
      _translator.onRetrySuccess;
  set onRetrySuccess(void Function(RetryEntry entry, String translated)? cb) =>
      _translator.onRetrySuccess = cb;

  // ── 对外翻译（对方说的 → 翻译给我听）──

  Future<String> translate(String text, {String? from, String? to}) async {
    if (text.isEmpty) return '';
    // TranslationService 内部已处理所有错误和回退
    return await _translator.translate(
      text,
      from ?? _peerLang,
      to ?? _myLang,
    );
  }

  /// 朗讀一段譯文。
  ///
  /// 若目前正在朗讀，只保留「最新一段」待播，避免字幕快速到達時
  /// 在 TTS 內部無限排隊、越播越落後。
  Future<void> speak(String text, {String? lang}) async {
    if (!_ttsEnabled || text.isEmpty) return;

    if (_speakLoopRunning) {
      _pendingSpeech = text;
      _pendingSpeechLang = lang;
      return;
    }

    _speakLoopRunning = true;
    try {
      var currentText = text;
      var currentLang = lang;
      while (currentText.isNotEmpty) {
        _lastSpoken = currentText;
        try {
          await _tts.configure(
            language: LanguageUtil.ttsLocale(currentLang ?? _myLang),
          );
          await _tts.speak(currentText);
        } catch (_) {}

        currentText = _pendingSpeech ?? '';
        currentLang = _pendingSpeechLang;
        _pendingSpeech = null;
        _pendingSpeechLang = null;
      }
    } finally {
      _speakLoopRunning = false;
    }
  }

  /// 立即停止朗讀並清空待播隊列。
  Future<void> interruptSpeaking() async {
    _pendingSpeech = null;
    _pendingSpeechLang = null;
    try {
      await _tts.stop();
    } catch (_) {}
  }

  bool get isSpeaking => _tts.isSpeaking;

  /// 粗判 STT 是否把剛播放的 TTS 聲音又收了回來。
  /// 只做保守比對，避免把使用者重複同一句話誤判成回聲。
  bool _looksLikeEcho(String text) {
    final a = _normalize(text);
    final b = _normalize(_lastSpoken);
    if (a.isEmpty || b.isEmpty) return false;
    if (b.contains(a) || a.contains(b)) return true;
    if (a.length < 4) return false;
    final bChars = b.split('').toSet();
    final common = a.split('').where(bChars.contains).length;
    return common / a.length >= 0.85;
  }

  String _normalize(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[\s.,!?;:，。！？；：、]'), '');

  // ── 本端语音识别（我说的 → 翻译给对面）──

  Future<void> start() async {
    if (_running) return;
    _speech ??= stt.SpeechToText();
    final ok = await _speech!.initialize();
    if (!ok) return;
    _running = true;
    _listen();
  }

  void _listen() async {
    while (_running) {
      // 事件驱动监听：不再轮询 stop/restart
      // pauseFor 参数控制静默自动停止，无需人工超时
      try {
        await _speech!.listen(
          onResult: (r) {
            final words = r.recognizedWords.trim();
            if (words.isEmpty) return;
            if (!r.finalResult) return;

            // 使用者開始新一句：先打斷上一段朗讀。
            if (bargeInEnabled && (_speakLoopRunning || _tts.isSpeaking)) {
              unawaited(interruptSpeaking());
            }
            // 忽略 TTS 被麥克風收回去的內容，避免自我翻譯循環。
            if (!_looksLikeEcho(words)) {
              _onSpeechResult(words);
            }
          },
          listenOptions: stt.SpeechListenOptions(
            localeId: LanguageUtil.sttLocale(_myLang),
            cancelOnError: true,
            partialResults: true,
            listenMode: stt.ListenMode.confirmation,
            pauseFor: const Duration(seconds: 2),
          ),
        );
      } catch (_) {
        // 监听异常退出（如语音权限丢失），短暂等待后重试
      }

      // listen() 因 pauseFor 静默超时或异常自然结束
      // 如果仍在运行，短暂停顿后重新开始监听
      if (_running) {
        await Future.delayed(const Duration(milliseconds: 200));
      }
    }
  }

  /// 事件驱动：收到一次完整语音结果后立即处理
  void _onSpeechResult(String text) {
    // 异步处理，不阻塞 onResult 回调
    unawaited(_processSpeechResult(text));
  }

  /// 处理一段已识别的语音（STT 回调与测试共用入口）。
  Future<void> processRecognizedSpeech(String text) =>
      _processSpeechResult(text);

  Future<void> _processSpeechResult(String text) async {
    if (text.isEmpty) return;

    final buffer = StringBuffer();
    try {
      await for (final chunk in _translator.translateStream(
        text,
        _myLang,
        _peerLang,
      )) {
        buffer.write(chunk);
        final partial = buffer.toString();
        _resultCtl.add(
          TranslationResult(
            original: text,
            translated: partial,
            sourceLang: _myLang,
            targetLang: _peerLang,
            isPartial: true,
          ),
        );
        onMySpeechPartial?.call(text, partial);
      }

      final translated = buffer.toString();
      _resultCtl.add(
        TranslationResult(
          original: text,
          translated: translated,
          sourceLang: _myLang,
          targetLang: _peerLang,
        ),
      );
      onMySpeech?.call(text, translated);
    } catch (e) {
      // 翻译失败时仍保留原文，让 UI 层决定如何处理
      _resultCtl.add(
        TranslationResult(
          original: text,
          translated: '[翻译失败]',
          sourceLang: _myLang,
          targetLang: _peerLang,
        ),
      );
    }
  }

  Future<void> stop() async {
    _running = false;
    await _speech?.stop();
  }

  bool get isRunning => _running;

  void dispose() {
    stop();
    unawaited(interruptSpeaking());
    unawaited(_tts.dispose());
    _resultCtl.close();
  }

  Future<void> _initTts() async {
    try {
      await _tts.configure(language: 'en-US', rate: 0.5, volume: 1.0);
    } catch (_) {}
  }
}
