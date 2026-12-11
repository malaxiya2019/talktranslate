import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:talktranslate/services/ice_metrics_service.dart';

void main() {
  group('IceMetricsService', () {
    test('上报指标 — 路径/鉴权/负载正确', () async {
      late http.Request captured;
      final service = IceMetricsService.withClient(MockClient((req) async {
        captured = req;
        return http.Response('{"ok":true}', 200);
      }));

      final ok = await service.report(
        serverUrl: 'wss://call.example.com/ws',
        token: 'jwt-token',
        metrics: {
          'callId': 'call-1',
          'connected': true,
          'relayUsed': false,
          'durationSec': 30,
        },
      );

      expect(ok, isTrue);
      expect(captured.url.toString(),
          equals('https://call.example.com/api/ice-metrics'));
      expect(captured.headers['Authorization'], equals('Bearer jwt-token'));
      final body = jsonDecode(captured.body) as Map;
      expect(body['callId'], equals('call-1'));
      expect(body['connected'], isTrue);
    });

    test('服务端拒绝返回 false', () async {
      final service = IceMetricsService.withClient(
        MockClient((_) async => http.Response('{"ok":false}', 500)),
      );
      final ok = await service.report(
        serverUrl: 'ws://127.0.0.1:3459',
        token: 'token',
        metrics: {'callId': 'call-1'},
      );
      expect(ok, isFalse);
    });

    test('空 token 直接失败且不发请求', () async {
      var called = false;
      final service = IceMetricsService.withClient(MockClient((_) async {
        called = true;
        return http.Response('{"ok":true}', 200);
      }));
      final ok = await service.report(
        serverUrl: 'ws://127.0.0.1:3459',
        token: '',
        metrics: {},
      );
      expect(ok, isFalse);
      expect(called, isFalse);
    });

    test('聚合查询解析', () async {
      final service = IceMetricsService.withClient(MockClient((req) async {
        expect(req.url.path, equals('/api/ice-summary'));
        return http.Response(
          jsonEncode({
            'ok': true,
            'summary': {'calls': 10, 'connectRatePct': 90.0},
          }),
          200,
        );
      }));

      final result = await service.summary(
        serverUrl: 'https://call.example.com',
        token: 'token',
      );
      expect(result, isNotNull);
      expect((result!['summary'] as Map)['calls'], equals(10));
    });

    test('聚合查询失败返回 null', () async {
      final service = IceMetricsService.withClient(
        MockClient((_) async => http.Response('error', 500)),
      );
      final result = await service.summary(
        serverUrl: 'ws://127.0.0.1:3459',
        token: 'token',
      );
      expect(result, isNull);
    });
  });
}
