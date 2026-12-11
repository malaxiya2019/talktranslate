import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'server_url.dart';

/// ICE / 通話質量指標上報
///
/// 通話結束後把候選類型統計與中繼使用情況上報到信令伺服器，
/// 用於統計接通率、中繼佔比和平均通話時長。
class IceMetricsService {
  IceMetricsService._(this._client);

  static final IceMetricsService _instance =
      IceMetricsService._(http.Client());

  factory IceMetricsService() => _instance;

  @visibleForTesting
  factory IceMetricsService.withClient(http.Client client) =>
      IceMetricsService._(client);

  final http.Client _client;

  Future<bool> report({
    required String serverUrl,
    required String token,
    required Map<String, dynamic> metrics,
  }) async {
    if (serverUrl.isEmpty || token.isEmpty) return false;
    try {
      final resp = await _client
          .post(
            Uri.parse('${httpBaseUrl(serverUrl)}/api/ice-metrics'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode(metrics),
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return false;
      final data = jsonDecode(resp.body) as Map;
      return data['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// 拉取聚合結果（調試 / 運維用）
  Future<Map<String, dynamic>?> summary({
    required String serverUrl,
    required String token,
  }) async {
    if (serverUrl.isEmpty || token.isEmpty) return null;
    try {
      final resp = await _client.get(
        Uri.parse('${httpBaseUrl(serverUrl)}/api/ice-summary'),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      final data = jsonDecode(resp.body) as Map;
      if (data['ok'] != true) return null;
      return Map<String, dynamic>.from(data);
    } catch (_) {
      return null;
    }
  }
}
