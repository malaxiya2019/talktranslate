import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'server_url.dart';

/// ICE 服务器配置服务
///
/// 默认仅使用公共 STUN；登录成功后向信令服务器换取
/// coturn 短期凭证（TURN REST API），用于对称 NAT / CGNAT 场景。
/// 服务端未配置 TURN 时保持 STUN-only，不阻断登录与通话。
class IceServerService {
  IceServerService._(this._client);

  static final IceServerService _instance = IceServerService._(http.Client());

  factory IceServerService() => _instance;

  /// 测试用：注入 http.Client
  @visibleForTesting
  factory IceServerService.withClient(http.Client client) =>
      IceServerService._(client);

  final http.Client _client;

  static const List<String> defaultStunUrls = [
    'stun:stun.l.google.com:19302',
    'stun:stun1.l.google.com:19302',
  ];

  List<Map<String, dynamic>> _iceServers = [
    {'urls': defaultStunUrls},
  ];

  DateTime? _expiresAt;

  List<Map<String, dynamic>> get iceServers =>
      List.unmodifiable(_iceServers);

  /// 当前配置是否包含 TURN 中继
  bool get hasTurn => _iceServers.any((server) {
    final urls = server['urls'];
    final list = urls is String ? [urls] : (urls as List?) ?? const [];
    return list.any((url) {
      final value = url.toString();
      return value.startsWith('turn:') || value.startsWith('turns:');
    });
  });

  bool get isExpired =>
      _expiresAt != null && DateTime.now().isAfter(_expiresAt!);

  /// 拉取短期 TURN 凭证。
  ///
  /// 返回 true 表示已更新 ICE 配置；失败时保留默认 STUN。
  Future<bool> refresh({
    required String serverUrl,
    required String token,
  }) async {
    if (serverUrl.isEmpty || token.isEmpty) return false;

    final baseUrl = httpBaseUrl(serverUrl);

    try {
      final resp = await _client
          .get(
            Uri.parse('$baseUrl/api/turn-credentials'),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(const Duration(seconds: 10));

      if (resp.statusCode != 200) return false;
      final data = jsonDecode(resp.body) as Map;
      if (data['ok'] != true) return false;

      final servers = data['iceServers'];
      if (servers is! List || servers.isEmpty) return false;

      final parsed = <Map<String, dynamic>>[];
      for (final entry in servers) {
        if (entry is! Map) continue;
        final urls = entry['urls'];
        if (urls is! String && urls is! List) continue;

        final server = <String, dynamic>{'urls': urls};
        if (entry['username'] is String) {
          server['username'] = entry['username'];
        }
        if (entry['credential'] is String) {
          server['credential'] = entry['credential'];
        }
        parsed.add(server);
      }
      if (parsed.isEmpty) return false;

      _iceServers = parsed;
      final ttl = data['ttl'];
      _expiresAt = ttl is int && ttl > 0
          ? DateTime.now().add(Duration(seconds: ttl))
          : null;
      return true;
    } catch (_) {
      return false;
    }
  }

  void reset() {
    _iceServers = [
      {'urls': defaultStunUrls},
    ];
    _expiresAt = null;
  }
}
