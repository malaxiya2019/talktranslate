import 'dart:async';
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

class _WeakClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest request) handler;
  int openaiCalls = 0;

  _WeakClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request.url.host == 'openai.test') openaiCalls++;
    return handler(request);
  }
}

http.StreamedResponse _sseResponse(String body) => http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      200,
    );

Future<TranslationService> _service(
  http.Client client, {
  Duration requestTimeout = const Duration(milliseconds: 50),
  Duration streamIdleTimeout = const Duration(milliseconds: 50),
}) async {
  final config = EngineConfigService.withStore(_MemoryStore());
  await config.saveApiKey(TranslationEngine.deepseek, 'k1');
  await config.saveApiKey(TranslationEngine.openai, 'k2');
  await config.saveBaseUrl(
    TranslationEngine.deepseek,
    'https://deepseek.test/v1',
  );
  await config.saveBaseUrl(
    TranslationEngine.openai,
    'https://openai.test/v1',
  );
  final service = TranslationService(
    config: config,
    client: client,
    requestTimeout: requestTimeout,
    streamIdleTimeout: streamIdleTimeout,
  );
  service.setEnginePriority([
    TranslationEngine.deepseek,
    TranslationEngine.openai,
  ]);
  return service;
}

const _fallbackBody =
    'data: {"choices":[{"delta":{"content":"fallback"}}]}\n'
    'data: [DONE]\n';

void main() {
  test('請求逾時（收不到回應頭）會回退到下一個引擎', () async {
    var slowCalls = 0;
    final client = _WeakClient((request) {
      if (request.url.host == 'deepseek.test') {
        slowCalls++;
        // 永不完成，模擬弱網下連線卡死。
        return Completer<http.StreamedResponse>().future;
      }
      return Future.value(_sseResponse(_fallbackBody));
    });

    final service = await _service(client);
    final chunks = await service
        .translateStream('Hello', 'en-US', 'zh-CN')
        .toList();

    expect(slowCalls, 1);
    expect(chunks, ['fallback']);
  });

  test('串流建立後長時間無資料會逾時並回退', () async {
    final stalled = StreamController<List<int>>();
    final client = _WeakClient((request) {
      if (request.url.host == 'deepseek.test') {
        return Future.value(
          http.StreamedResponse(stalled.stream, 200),
        );
      }
      return Future.value(_sseResponse(_fallbackBody));
    });

    final service = await _service(client);
    final chunks = await service
        .translateStream('Hello', 'en-US', 'zh-CN')
        .toList();

    expect(chunks, ['fallback']);
    expect(client.openaiCalls, 1);
    await stalled.close();
  });

  test('已輸出部分譯文後斷流，不再切換引擎避免拼接重複', () async {
    final partial = StreamController<List<int>>();
    final client = _WeakClient((request) {
      if (request.url.host == 'deepseek.test') {
        partial.add(utf8.encode(
          'data: {"choices":[{"delta":{"content":"partial"}}]}\n',
        ));
        return Future.value(http.StreamedResponse(partial.stream, 200));
      }
      return Future.value(_sseResponse(_fallbackBody));
    });

    final service = await _service(client);
    final chunks = await service
        .translateStream('Hello', 'en-US', 'zh-CN')
        .toList();

    expect(chunks, ['partial']);
    expect(client.openaiCalls, 0);
    await partial.close();
  });

  test('忽略 SSE 心跳與非 JSON 行，只輸出有效譯文', () async {
    final client = _WeakClient((request) async {
      return _sseResponse(
        ': keepalive\n'
        'data: not-json\n'
        'data: {"choices":[{"delta":{"content":"ok"}}]}\n'
        'data: [DONE]\n',
      );
    });

    final service = await _service(client);
    final chunks = await service
        .translateStream('Hello', 'en-US', 'zh-CN')
        .toList();

    expect(chunks, ['ok']);
  });

  test('UTF-8 字元被拆在多個封包時仍能正確解碼', () async {
    final body = utf8.encode(
      'data: {"choices":[{"delta":{"content":"你好"}}]}\n'
      'data: [DONE]\n',
    );
    final split = body.length ~/ 2;
    final client = _WeakClient((request) async {
      return http.StreamedResponse(
        Stream.fromIterable([body.sublist(0, split), body.sublist(split)]),
        200,
      );
    });

    final service = await _service(client);
    final chunks = await service
        .translateStream('Hello', 'en-US', 'zh-CN')
        .toList();

    expect(chunks, ['你好']);
  });
}
