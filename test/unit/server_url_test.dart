import 'package:test/test.dart';
import 'package:talktranslate/services/server_url.dart';

void main() {
  group('httpBaseUrl', () {
    test('ws → http，保留端口', () {
      expect(httpBaseUrl('ws://1.2.3.4:3459'), 'http://1.2.3.4:3459');
    });

    test('wss → https，并去除 /ws 路径', () {
      expect(httpBaseUrl('wss://call.example.com/ws'), 'https://call.example.com');
    });

    test('无协议时默认 https', () {
      expect(httpBaseUrl('call.example.com'), 'https://call.example.com');
    });

    test('已是 https 时保留端口并去路径', () {
      expect(
        httpBaseUrl('https://call.example.com:8443/api'),
        'https://call.example.com:8443',
      );
    });

    test('空地址返回空', () {
      expect(httpBaseUrl('  '), isEmpty);
    });
  });
}
