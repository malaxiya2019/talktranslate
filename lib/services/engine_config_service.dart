import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';

/// 可用的翻译引擎
enum TranslationEngine {
  /// 系统内置引擎（预留，当前未实现，返回错误提示）
  system,
  deepseek,
  openai,
  claude,
  deepl,
  baidu,
}

/// 键值存储抽象 — 生产环境用加密存储，测试环境可注入内存实现
abstract class EngineConfigStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// 生产实现：FlutterSecureStorage 硬件级加密存储
class SecureEngineConfigStore implements EngineConfigStore {
  const SecureEngineConfigStore();

  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } catch (_) {}
  }

  @override
  Future<void> delete(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (_) {}
  }
}

/// 翻译引擎配置服务 — 加密存储 + 连接测试
///
/// API Key 通过 FlutterSecureStorage 硬件级加密存储，
/// 不写入 SharedPreferences。
class EngineConfigService {
  static final EngineConfigService _instance = EngineConfigService._();
  factory EngineConfigService() => _instance;

  final EngineConfigStore _store;

  EngineConfigService._() : _store = const SecureEngineConfigStore();

  /// 测试用：注入自定义存储实现
  EngineConfigService.withStore(this._store);

  // ── Key 管理 ──

  Future<void> saveApiKey(TranslationEngine engine, String key) =>
      _store.write('API_KEY_${engine.name}', key);

  Future<String?> getApiKey(TranslationEngine engine) =>
      _store.read('API_KEY_${engine.name}');

  Future<void> deleteApiKey(TranslationEngine engine) =>
      _store.delete('API_KEY_${engine.name}');

  Future<void> saveBaseUrl(TranslationEngine engine, String url) =>
      _store.write('BASE_URL_${engine.name}', url);

  Future<String?> getBaseUrl(TranslationEngine engine) =>
      _store.read('BASE_URL_${engine.name}');

  // ── 模型名管理 ──

  Future<void> saveModelName(TranslationEngine engine, String model) =>
      _store.write('MODEL_${engine.name}', model);

  Future<String?> getModelName(TranslationEngine engine) =>
      _store.read('MODEL_${engine.name}');

  /// 默认模型名（当用户未自定义时使用）
  String defaultModelName(TranslationEngine engine) {
    switch (engine) {
      case TranslationEngine.deepseek:
        return 'deepseek-chat';
      case TranslationEngine.openai:
        return 'gpt-4o-mini';
      case TranslationEngine.claude:
        return 'claude-3-haiku-20240307';
      case TranslationEngine.deepl:
        return ''; // DeepL 无模型概念
      case TranslationEngine.baidu:
        return ''; // 百度翻译无模型概念
      case TranslationEngine.system:
        return '';
    }
  }

  // ── 引擎终结点 ──

  String defaultEndpoint(TranslationEngine engine) {
    switch (engine) {
      case TranslationEngine.deepseek:
        return 'https://api.deepseek.com/v1';
      case TranslationEngine.openai:
        return 'https://api.openai.com/v1';
      case TranslationEngine.claude:
        return 'https://api.anthropic.com/v1';
      case TranslationEngine.deepl:
        return 'https://api-free.deepl.com/v2';
      case TranslationEngine.baidu:
        return 'https://api.fanyi.baidu.com/api';
      case TranslationEngine.system:
        return '';
    }
  }

  // ── DeepSeek 连接测试 ──

  Future<bool> testDeepSeekConnection({
    required String apiKey,
    String? baseUrl,
  }) async {
    final endpoint = baseUrl?.isNotEmpty == true
        ? baseUrl!
        : defaultEndpoint(TranslationEngine.deepseek);

    try {
      final response = await http.post(
        Uri.parse('$endpoint/chat/completions'),
        headers: {
          'Authorization': 'Bearer $apiKey',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'model': 'deepseek-chat',
          'messages': [
            {'role': 'user', 'content': 'ping'},
          ],
          'max_tokens': 1,
        }),
      ).timeout(const Duration(seconds: 5));

      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  // ── 通用连接测试（自动适配引擎） ──

  Future<({bool ok, String? message})> testConnection(
    TranslationEngine engine, {
    required String apiKey,
    String? baseUrl,
  }) async {
    final endpoint = baseUrl?.isNotEmpty == true
        ? baseUrl!
        : defaultEndpoint(engine);

    if (endpoint.isEmpty) {
      return (ok: false, message: '系统内置引擎无需配置');
    }

    try {
      final uri = Uri.parse('$endpoint/chat/completions');
      final response = await http.post(
        uri,
        headers: {
          'Authorization': 'Bearer $apiKey',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'model': _modelName(engine),
          'messages': [
            {'role': 'user', 'content': 'Hello'},
          ],
          'max_tokens': 5,
        }),
      ).timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        return (ok: true, message: null);
      } else {
        final body = jsonDecode(response.body);
        final err = body['error']?['message'] ?? 'HTTP ${response.statusCode}';
        return (ok: false, message: '$err');
      }
    } catch (e) {
      return (ok: false, message: '$e');
    }
  }

  String _modelName(TranslationEngine engine) {
    switch (engine) {
      case TranslationEngine.deepseek:
        return 'deepseek-chat';
      case TranslationEngine.openai:
        return 'gpt-3.5-turbo';
      case TranslationEngine.claude:
        return 'claude-3-haiku-20240307';
      default:
        return 'deepseek-chat';
    }
  }

  // ── 目标语言管理 ──

  String _targetLanguage = 'en-US';

  String get targetLanguage => _targetLanguage;

  /// 设置翻译引擎的目标语言（对方听到的语言）
  void setTargetLanguage(String lang) {
    _targetLanguage = lang;
  }
}
