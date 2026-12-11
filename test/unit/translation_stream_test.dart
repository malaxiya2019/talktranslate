import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:talktranslate/services/engine_config_service.dart';
import 'package:talktranslate/services/translation_service.dart';

class _MemoryStore implements EngineConfigStore {
  final Map<String, String> _data = {};

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _data.remove(key);
  }
}

class _FakeClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest request) handler;

  _FakeClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handler(request);
}

http.StreamedResponse _sse(List<String> lines, {int status = 200}) {
  final body = lines.map((line) => '$line\n').join();
  return http.StreamedResponse(Stream.value(utf8.encode(body)), status);
}

Future<TranslationService> _service({
  required List<TranslationEngine> priority,
  required Map<TranslationEngine, String> endpoints,
  required http.Client client,
}) async {
  final config = EngineConfigService.withStore(_MemoryStore());
  for (final engine in priority) {
    await config.saveApiKey(engine, 'test-key');
    final endpoint = endpoints[engine];
    if (endpoint != null) {
      await config.saveBaseUrl(engine, endpoint);
    }
  }
  final service = TranslationService(config: config, client: client);
  service.setEnginePriority(priority);
  return service;
}

void main() {
  test('OpenAI 兼容引擎可逐段回傳 SSE 譯文', () async {
    late http.BaseRequest captured;
    final service = await _service(
      priority: [TranslationEngine.deepseek],
      endpoints: {TranslationEngine.deepseek: 'https://deepseek.test/v1'},
      client: _FakeClient((request) async {
        captured = request;
        return _sse([
          'data: {"choices":[{"delta":{"content":"你"}}]}',
          'data: {"choices":[{"delta":{"content":"好"}}]}',
          'data: [DONE]',
        ]);
      }),
    );

    final chunks = await service
        .translateStream('Hello', 'en-US', 'zh-CN')
        .toList();

    expect(chunks, ['你', '好']);
    expect(captured.url.path, '/v1/chat/completions');
    expect((captured as http.Request).body, contains('"stream":true'));
    expect(service.pendingRetryCount, 0);
  });

  test('串流引擎失敗且尚未輸出時回退到下一個引擎', () async {
    final service = await _service(
      priority: [TranslationEngine.deepseek, TranslationEngine.openai],
      endpoints: {
        TranslationEngine.deepseek: 'https://deepseek.test/v1',
        TranslationEngine.openai: 'https://openai.test/v1',
      },
      client: _FakeClient((request) async {
        if (request.url.host == 'deepseek.test') {
          return _sse(['upstream error'], status: 500);
        }
        return _sse([
          'data: {"choices":[{"delta":{"content":"fallback"}}]}',
          'data: [DONE]',
        ]);
      }),
    );

    final chunks = await service
        .translateStream('Hello', 'en-US', 'zh-CN')
        .toList();

    expect(chunks, ['fallback']);
    expect(service.pendingRetryCount, 0);
  });

  test('非串流引擎回退為一次性結果', () async {
    final service = await _service(
      priority: [TranslationEngine.deepl],
      endpoints: {TranslationEngine.deepl: 'https://deepl.test/v2'},
      client: _FakeClient((request) async {
        return http.StreamedResponse(
          Stream.value(utf8.encode(
            jsonEncode({
              'translations': [
                {'text': '你好'},
              ],
            }),
          )),
          200,
        );
      }),
    );

    final chunks = await service
        .translateStream('Hello', 'en-US', 'zh-CN')
        .toList();

    expect(chunks, ['你好']);
  });

  test('Claude 串流解析 content_block_delta', () async {
    final service = await _service(
      priority: [TranslationEngine.claude],
      endpoints: {TranslationEngine.claude: 'https://claude.test/v1'},
      client: _FakeClient((request) async {
        expect(request.headers['x-api-key'], 'test-key');
        expect(request.headers['anthropic-version'], '2023-06-01');
        return _sse([
          'event: content_block_delta',
          'data: {"type":"content_block_delta","delta":{"text":"你"}}',
          'data: {"type":"content_block_delta","delta":{"text":"好"}}',
          'data: {"type":"message_stop"}',
        ]);
      }),
    );

    final chunks = await service
        .translateStream('Hello', 'en-US', 'zh-CN')
        .toList();

    expect(chunks, ['你', '好']);
  });

  test('全部引擎失敗時回傳失敗文字並入重試隊列', () async {
    final service = await _service(
      priority: [TranslationEngine.deepseek],
      endpoints: {TranslationEngine.deepseek: 'https://deepseek.test/v1'},
      client: _FakeClient((request) async => _sse([], status: 503)),
    );

    final chunks = await service
        .translateStream('Hello', 'en-US', 'zh-CN')
        .toList();

    expect(chunks.single, startsWith('[翻译失败]'));
    expect(service.pendingRetryCount, 1);
  });
}
