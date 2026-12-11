import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:talktranslate/services/ice_server_service.dart';

void main() {
  group('IceServerService', () {
    test('默认仅 STUN', () {
      final service = IceServerService.withClient(
        MockClient((_) async => http.Response('', 500)),
      );
      expect(service.hasTurn, isFalse);
      expect(service.iceServers.length, equals(1));
      expect(
        service.iceServers.first['urls'],
        equals(IceServerService.defaultStunUrls),
      );
    });

    test('成功拉取短期 TURN 凭证', () async {
      late http.Request captured;
      final service = IceServerService.withClient(MockClient((req) async {
        captured = req;
        return http.Response(
          jsonEncode({
            'ok': true,
            'turn': true,
            'ttl': 3600,
            'iceServers': [
              {
                'urls': ['stun:stun.example.com:3478'],
              },
              {
                'urls': ['turn:turn.example.com:3478?transport=udp'],
                'username': '1700000000:user-1',
                'credential': 'signed-credential=',
              },
            ],
          }),
          200,
        );
      }));

      final ok = await service.refresh(
        serverUrl: 'wss://call.example.com/ws',
        token: 'jwt-token',
      );

      expect(ok, isTrue);
      expect(captured.url.toString(),
          equals('https://call.example.com/api/turn-credentials'));
      expect(captured.headers['Authorization'], equals('Bearer jwt-token'));
      expect(service.hasTurn, isTrue);
      expect(service.iceServers.length, equals(2));
      expect(service.iceServers[1]['username'], equals('1700000000:user-1'));
      expect(service.iceServers[1]['credential'], equals('signed-credential='));
      expect(service.isExpired, isFalse);
    });

    test('401 时保留 STUN 配置', () async {
      final service = IceServerService.withClient(
        MockClient((_) async => http.Response('{"ok":false}', 401)),
      );
      final ok = await service.refresh(
        serverUrl: 'ws://127.0.0.1:3459',
        token: 'bad-token',
      );
      expect(ok, isFalse);
      expect(service.hasTurn, isFalse);
    });

    test('异常 JSON 不抛异常', () async {
      final service = IceServerService.withClient(
        MockClient((_) async => http.Response('not-json', 200)),
      );
      final ok = await service.refresh(
        serverUrl: 'ws://127.0.0.1:3459',
        token: 'token',
      );
      expect(ok, isFalse);
      expect(service.hasTurn, isFalse);
    });

    test('reset 恢复 STUN-only', () async {
      final service = IceServerService.withClient(MockClient((_) async {
        return http.Response(
          jsonEncode({
            'ok': true,
            'ttl': 60,
            'iceServers': [
              {
                'urls': ['turn:turn.example.com:3478'],
                'username': 'u',
                'credential': 'c',
              },
            ],
          }),
          200,
        );
      }));
      await service.refresh(
        serverUrl: 'ws://127.0.0.1:3459',
        token: 'token',
      );
      expect(service.hasTurn, isTrue);

      service.reset();
      expect(service.hasTurn, isFalse);
      expect(service.iceServers.length, equals(1));
    });
  });
}
