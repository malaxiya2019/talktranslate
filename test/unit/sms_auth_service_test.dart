import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:talktranslate/services/sms_auth_service.dart';

void main() {
  group('SmsAuthService', () {
    test('发送验证码 — 路径与负载正确', () async {
      late http.Request captured;
      final service = SmsAuthService.withClient(MockClient((req) async {
        captured = req;
        return http.Response('{"ok":true}', 200);
      }));

      final result = await service.sendCode(
        serverUrl: 'wss://call.example.com/ws',
        phone: '+8613800138000',
      );

      expect(result.ok, isTrue);
      expect(captured.url.toString(),
          equals('https://call.example.com/api/sms/send-code'));
      final body = jsonDecode(captured.body) as Map;
      expect(body['phone'], equals('+8613800138000'));
      expect(body['purpose'], equals('login'));
    });

    test('校验验证码成功返回 token', () async {
      final service = SmsAuthService.withClient(MockClient((req) async {
        expect(req.url.path, equals('/api/sms/verify-code'));
        return http.Response(
          jsonEncode({'ok': true, 'token': 'jwt-token'}),
          200,
        );
      }));

      final result = await service.verifyCode(
        serverUrl: 'ws://127.0.0.1:3459',
        phone: '+8613800138000',
        code: '123456',
      );

      expect(result.ok, isTrue);
      expect(result.token, equals('jwt-token'));
    });

    test('验证码错误返回服务端消息', () async {
      final service = SmsAuthService.withClient(MockClient((_) async {
        return http.Response(
          jsonEncode({'ok': false, 'message': '验证码无效或已过期'}),
          200,
        );
      }));

      final result = await service.verifyCode(
        serverUrl: 'ws://127.0.0.1:3459',
        phone: '+8613800138000',
        code: '000000',
      );

      expect(result.ok, isFalse);
      expect(result.token, isNull);
      expect(result.message, contains('无效'));
    });

    test('服务端 429 仍可解析消息', () async {
      final service = SmsAuthService.withClient(MockClient((_) async {
        return http.Response(
          jsonEncode({'ok': false, 'message': '尝试次数过多'}),
          429,
        );
      }));

      final result = await service.verifyCode(
        serverUrl: 'ws://127.0.0.1:3459',
        phone: '+8613800138000',
        code: '000000',
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('过多'));
    });

    test('空服务器地址直接失败', () async {
      var called = false;
      final service = SmsAuthService.withClient(MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      }));
      final result = await service.sendCode(
        serverUrl: '',
        phone: '+8613800138000',
      );
      expect(result.ok, isFalse);
      expect(called, isFalse);
    });

    test('非 JSON 响应不抛异常', () async {
      final service = SmsAuthService.withClient(
        MockClient((_) async => http.Response('bad gateway', 502)),
      );
      final result = await service.verifyCode(
        serverUrl: 'ws://127.0.0.1:3459',
        phone: '+8613800138000',
        code: '123456',
      );
      expect(result.ok, isFalse);
      expect(result.message, isNotNull);
    });
  });
}
