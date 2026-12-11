import 'package:flutter/foundation.dart';

/// 登录状态机 — 与 UI 解耦，仅处理表单状态
///
/// 按钮使能条件：手机号 >= 9 位 && 已勾选协议（不锁网络状态）
/// 验证码由服务端短信网关校验，参见 SmsAuthService。
class LoginProvider extends ChangeNotifier {
  String _countryCode = '+86';
  String _phoneNumber = '';
  bool _isAgreed = false;
  bool _isConnecting = false;
  String? _errorMessage;

  String get countryCode => _countryCode;
  String get phoneNumber => _phoneNumber;
  bool get isAgreed => _isAgreed;
  bool get isConnecting => _isConnecting;
  String? get errorMessage => _errorMessage;
  bool get isConnected => _isConnecting;

  /// 按钮使能 — 只校验手机号和协议，不锁网络
  bool get isLoginButtonEnabled =>
      _phoneNumber.length >= 9 && _isAgreed;

  String get e164Phone {
    final clean = _phoneNumber.replaceAll(RegExp(r'^0+'), '');
    return '$_countryCode$clean';
  }

  void setCountryCode(String code) {
    _countryCode = code;
    notifyListeners();
  }

  void setPhoneNumber(String phone) {
    _phoneNumber = phone;
    notifyListeners();
  }

  void setAgreed(bool agreed) {
    _isAgreed = agreed;
    notifyListeners();
  }

  void setConnecting(bool connecting) {
    _isConnecting = connecting;
    notifyListeners();
  }

  void setError(String? msg) {
    _errorMessage = msg;
    notifyListeners();
  }

  void reset() {
    _countryCode = '+86';
    _phoneNumber = '';
    _isAgreed = false;
    _isConnecting = false;
    _errorMessage = null;
    notifyListeners();
  }
}
