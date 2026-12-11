import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'server_url.dart';

class SmsResult {
  const SmsResult({required this.ok, this.message, this.token, this.devCode});

  final bool ok;
  final String? message;
  final String? token;
  final String? devCode;
}

/// 短信验证码登录 — 与服务端 /api/sms/* 对接
///
/// 验证码由服务端短信网关发送，客户端不再本地绕过。
class SmsAuthService {
  SmsAuthService._(this._client);

  static final SmsAuthService _instance = SmsAuthService._(http.Client());

  factory SmsAuthService() => _instance;

  @visibleForTesting
  factory SmsAuthService.withClient(http.Client client) =>
      SmsAuthService._(client);

  final http.Client _client;

  Future<SmsResult> sendCode({
    required String serverUrl,
    required String phone,
    String purpose = 'login',
  }) async {
    return _post('/api/sms/send-code', serverUrl, {
      'phone': phone,
      'purpose': purpose,
    });
  }

  Future<SmsResult> verifyCode({
    required String serverUrl,
    required String phone,
    required String code,
  }) async {
    return _post('/api/sms/verify-code', serverUrl, {
      'phone': phone,
      'code': code,
    });
  }

  Future<SmsResult> _post(
    String path,
    String serverUrl,
    Map<String, dynamic> body,
  ) async {
    if (serverUrl.isEmpty) {
      return const SmsResult(ok: false, message: '请先填写服务器地址');
    }
    try {
      final resp = await _client
          .post(
            Uri.parse('${httpBaseUrl(serverUrl)}$path'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 10));

      final data = jsonDecode(resp.body) as Map;
      return SmsResult(
        ok: data['ok'] == true,
        message: data['message'] as String?,
        token: data['token'] as String?,
        devCode: data['devCode'] as String?,
      );
    } catch (e) {
      return SmsResult(ok: false, message: '网络错误: $e');
    }
  }
}
