/// 将 WebSocket 地址转换为 REST API 的 HTTP 源地址。
///
/// 兼容：
///   ws://1.2.3.4:3459        → http://1.2.3.4:3459
///   wss://domain/ws          → https://domain
///   https://domain/api       → https://domain
String httpBaseUrl(String serverUrl) {
  final raw = serverUrl.trim();
  if (raw.isEmpty) return '';

  var normalized = raw;
  if (normalized.startsWith('wss://')) {
    normalized = 'https://${normalized.substring(6)}';
  } else if (normalized.startsWith('ws://')) {
    normalized = 'http://${normalized.substring(5)}';
  } else if (!normalized.startsWith('http://') &&
      !normalized.startsWith('https://')) {
    normalized = 'https://$normalized';
  }

  try {
    final uri = Uri.parse(normalized);
    if (uri.host.isEmpty) return normalized;
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
    ).toString();
  } catch (_) {
    return normalized;
  }
}
