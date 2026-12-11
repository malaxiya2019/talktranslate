import "package:flutter/foundation.dart";
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../providers/app_provider.dart';
import '../providers/call_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/login_provider.dart';
import '../services/sms_auth_service.dart';
import '../widgets/language_selector_bottom_sheet.dart';
import 'call_screen.dart';
import 'settings_screen.dart';
import 'history_screen.dart';
import 'register_screen.dart';
import '../l10n/l10n.dart';
import 'forgot_password_screen.dart';

/// 国家代码
class CountryCode {
  final String flag;
  final String code;
  final String name;
  final String dial;
  const CountryCode(this.flag, this.code, this.name, this.dial);
  static const list = [
    CountryCode('🇨🇳', '+86', '中国', '+86'),
    CountryCode('🇭🇰', '+852', '香港', '+852'),
    CountryCode('🇹🇼', '+886', '台湾', '+886'),
    CountryCode('🇺🇸', '+1', 'United States', '+1'),
    CountryCode('🇬🇧', '+44', 'United Kingdom', '+44'),
    CountryCode('🇯🇵', '+81', '日本', '+81'),
    CountryCode('🇰🇷', '+82', '대한민국', '+82'),
    CountryCode('🇸🇬', '+65', 'Singapore', '+65'),
    CountryCode('🇲🇾', '+60', 'Malaysia', '+60'),
    CountryCode('🇻🇳', '+84', 'Việt Nam', '+84'),
    CountryCode('🇹🇭', '+66', 'ไทย', '+66'),
    CountryCode('🇮🇩', '+62', 'Indonesia', '+62'),
    CountryCode('🇮🇳', '+91', 'India', '+91'),
    CountryCode('🇦🇺', '+61', 'Australia', '+61'),
    CountryCode('🇫🇷', '+33', 'France', '+33'),
    CountryCode('🇩🇪', '+49', 'Germany', '+49'),
    CountryCode('🇪🇸', '+34', 'Spain', '+34'),
    CountryCode('🇧🇷', '+55', 'Brasil', '+55'),
    CountryCode('🇷🇺', '+7', 'Россия', '+7'),
  ];
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _phoneCtl = TextEditingController();
  final _codeCtl = TextEditingController();
  final _dialCtl = TextEditingController();
  final _serverCtl = TextEditingController();
  bool _agreed = false;
  CountryCode _country = CountryCode.list[0];
  bool _sentCode = false;
  int _codeCountdown = 0;
  bool _showWizard = true;
  int _logoTapCount = 0;

  static const _defaultServer = '';
  final _loginProvider = LoginProvider();
  final _smsService = SmsAuthService();
  bool _smsBusy = false;

  @override
  void initState() {
    super.initState();
    _loginProvider.addListener(_onLoginStateChanged);
    _loginProvider.setCountryCode(_country.dial);
    _phoneCtl.addListener(() => _loginProvider.setPhoneNumber(_phoneCtl.text));
  }

  void _onLoginStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 已登录则跳过向导
    final p = context.read<AppProvider>();
    if (p.connected && _showWizard) {
      setState(() => _showWizard = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 已登录或嵌入 AppShell 时跳过向导
    final isEmbedded = ModalRoute.of(context)?.settings.name == '/app';
    if (_showWizard && !isEmbedded) {
      final p = context.read<AppProvider>();
      if (!p.connected) return _buildWizard();
    }
    if (_showWizard) _showWizard = false;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          SystemNavigator.pop();
        }
      },
      child: Scaffold(
      body: Consumer<AppProvider>(
        builder: (context, p, _) {
          if (p.toast != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text(p.toast!)));
              p.clearToast();
            });
          }
          if (!p.connected) return _buildLogin(p);
          return _buildContacts(p);
        },
      ),
    ),
    );
  }

  // ── 首次启动向导 ──

  int _wizardPage = 0;
  Widget _buildWizard() {
    final pages = [
      _wizardPageData(
        '🗣️',
        L10n.of(context)!.welcome,
        L10n.of(context)!.welcomeDesc,
      ),
      _wizardPageData('🌍', L10n.of(context)!.multiLang, L10n.of(context)!.multiLangDesc),
      _wizardPageData('🔒', L10n.of(context)!.secure, L10n.of(context)!.secureDesc),
    ];

    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Column(
          children: [
            Spacer(flex: 2),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 40),
              child: Column(
                children: [
                  Text(
                    pages[_wizardPage].emoji,
                    style: const TextStyle(fontSize: 64),
                  ),
                  SizedBox(height: 24),
                  Text(
                    pages[_wizardPage].title,
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  SizedBox(height: 12),
                  Text(
                    pages[_wizardPage].desc,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      color: Colors.grey[600],
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
            Spacer(),
            // 指示点
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(
                3,
                (i) => Container(
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  width: _wizardPage == i ? 24 : 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: _wizardPage == i ? Colors.blue : Colors.grey[300],
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
            ),
            SizedBox(height: 32),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton(
                  onPressed: () {
                    if (_wizardPage < 2)
                      setState(() => _wizardPage++);
                    else
                      setState(() => _showWizard = false);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1E88E5),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    _wizardPage < 2 ? L10n.of(context)!.next : L10n.of(context)!.start,
                    style: const TextStyle(fontSize: 16),
                  ),
                ),
              ),
            ),
            if (_wizardPage < 2)
              TextButton(
                onPressed: () => setState(() => _showWizard = false),
                child: Text(L10n.of(context)!.skip, style: TextStyle(color: Colors.grey[400])),
              ),
            SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  ({String emoji, String title, String desc}) _wizardPageData(
    String emoji,
    String title,
    String desc,
  ) => (emoji: emoji, title: title, desc: desc);

  // ── 登录页 ──

  Widget _buildLogin(AppProvider p) {
    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // 连接状态 + 语言切换
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Spacer(),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8, height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _serverCtl.text.contains('localhost')
                              ? Colors.orange : Colors.green,
                        ),
                      ),
                      SizedBox(width: 6),
                      Text(
                        _serverCtl.text.contains('localhost') ? '未连接' : '就绪',
                        style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                      ),
                    ],
                  ),
                  Spacer(),
                  InkWell(
                    onTap: () => _showLanguagePicker(context),
                    child: Padding(
                      padding: EdgeInsets.all(4),
                      child: Text('🌐', style: TextStyle(fontSize: 20)),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 24),

              // Logo (连续点击5次进入开发者模式)
              GestureDetector(
                onTap: () async {
                  _logoTapCount++;
                  if (_logoTapCount >= 5) {
                    _logoTapCount = 0;
                    final url = await _showDevDialog(context);
                    if (url != null) {
                      _serverCtl.text = url;
                      await context.read<SettingsProvider>().setServer(url);
                    }
                  }
                },
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: Colors.blue.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Icon(
                    Icons.translate,
                    size: 40,
                    color: Colors.blue,
                  ),
                ),
              ),
              SizedBox(height: 16),
              Text(L10n.of(context)!.appName,
                style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
              ),
              Text(L10n.of(context)!.appDesc,
                style: TextStyle(fontSize: 13, color: Colors.grey[500]),
              ),
              SizedBox(height: 32),

              // 服务器 (可折叠) — Release 包隐藏
              if (!kReleaseMode)
              Container(
                margin: const EdgeInsets.only(bottom: 16),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.grey[50],
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.grey[200]!),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Icon(Icons.dns, size: 16, color: Colors.grey[500]),
                        SizedBox(width: 6),
                        Text(L10n.of(context)!.serverConfig,
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.grey[500],
                          ),
                        ),
                        Spacer(),
                        TextButton(
                          onPressed: () => _serverCtl.text = _defaultServer,
                          child: Text(L10n.of(context)!.default_,
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                    TextField(
                      controller: _serverCtl,
                      decoration: InputDecoration(
                        hintText: L10n.of(context)!.serverHint,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none,
                        ),
                        filled: true,
                        fillColor: Colors.white,
                        isDense: true,
                        contentPadding: const EdgeInsets.fromLTRB(
                          12,
                          10,
                          12,
                          10,
                        ),
                      ),
                      style: const TextStyle(fontSize: 13),
                    ),
                  ],
                ),
              ),

              // 手机号
              Container(
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey[300]!),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    InkWell(
                      onTap: () => _showCountryPicker(),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        height: 48,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _country.flag,
                              style: const TextStyle(fontSize: 20),
                            ),
                            SizedBox(width: 4),
                            Text(
                              _country.dial,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Icon(
                              Icons.arrow_drop_down,
                              size: 20,
                              color: Colors.grey,
                            ),
                          ],
                        ),
                      ),
                    ),
                    Container(width: 1, height: 28, color: Colors.grey[300]),
                    Expanded(
                      child: TextField(
                        controller: _phoneCtl,
                        decoration: InputDecoration(
                          hintText: L10n.of(context)!.enterPhone,
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.fromLTRB(12, 14, 12, 14),
                        ),
                        keyboardType: TextInputType.phone,
                        style: const TextStyle(fontSize: 16),
                      ),
                    ),
                  ],
                ),
              ),

              // 获取验证码
              if (!_sentCode) ...[
                SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 44,
                  child: OutlinedButton(
                    onPressed: (_smsBusy || _phoneCtl.text.trim().length < 9)
                        ? null
                        : () async {
                            final settings =
                                context.read<SettingsProvider>();
                            final server = _serverCtl.text.trim();
                            if (server.isEmpty) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('请先填写服务器地址'),
                                ),
                              );
                              return;
                            }
                            await settings.setServer(server);
                            setState(() => _smsBusy = true);
                            final result = await _smsService.sendCode(
                              serverUrl: server,
                              phone: _loginProvider.e164Phone,
                            );
                            if (!mounted) return;
                            setState(() {
                              _smsBusy = false;
                              if (result.ok) {
                                _sentCode = true;
                                _codeCountdown = 60;
                              }
                            });
                            if (!result.ok) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    result.message ?? '验证码发送失败',
                                  ),
                                ),
                              );
                              return;
                            }
                            _startCountdown();
                            // 仅本地开发（服务端 SMS_EXPOSE_CODE）会返回 devCode
                            if (result.devCode != null) {
                              _codeCtl.text = result.devCode!;
                            }
                          },
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(
                        color: Colors.blue.withValues(alpha: 0.3),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: Text(L10n.of(context)!.getCode,
                      style: TextStyle(fontSize: 15, color: Colors.blue[600]),
                    ),
                  ),
                ),
              ],

              // 验证码输入
              if (_sentCode) ...[
                SizedBox(height: 12),
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey[300]!),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        height: 48,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.sms, size: 18, color: Colors.grey[500]),
                            SizedBox(width: 6),
                            Text(L10n.of(context)!.verificationCode,
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.grey[500],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(width: 1, height: 28, color: Colors.grey[300]),
                      Expanded(
                        child: TextField(
                          controller: _codeCtl,
                          decoration: InputDecoration(
                            hintText: L10n.of(context)!.codeHint,
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.fromLTRB(
                              12,
                              14,
                              12,
                              14,
                            ),
                            suffixText: _codeCountdown > 0 ? '重新获取 (${_codeCountdown}s)' : L10n.of(context)!.resend,
                            suffixStyle: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[400],
                            ),
                          ),
                          keyboardType: TextInputType.number,
                          style: const TextStyle(
                            fontSize: 16,
                            letterSpacing: 8,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              SizedBox(height: 24),

              // 登录按钮
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton(
                  onPressed:
                      (_loginProvider.isLoginButtonEnabled &&
                          !_smsBusy &&
                          _codeCtl.text.length >= 4)
                      ? () async {
                            final settings =
                                context.read<SettingsProvider>();
                            final server = _serverCtl.text.trim();
                            if (server.isEmpty) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('请先填写服务器地址'),
                                ),
                              );
                              return;
                            }
                            setState(() => _smsBusy = true);
                            final result = await _smsService.verifyCode(
                              serverUrl: server,
                              phone: _loginProvider.e164Phone,
                              code: _codeCtl.text.trim(),
                            );
                            if (!mounted) return;
                            if (!result.ok || result.token == null) {
                              setState(() => _smsBusy = false);
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    result.message ?? '验证码错误',
                                  ),
                                ),
                              );
                              return;
                            }
                            // 保存服务端签发的 JWT 后再建立信令连接
                            p.setAuthToken(result.token!);
                            await settings.setServer(server);
                            await p.login(_loginProvider.e164Phone);
                            if (!mounted) return;
                            setState(() => _smsBusy = false);
                            if (p.connected) {
                              Navigator.pushReplacementNamed(context, '/app');
                            }
                          }
                      : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1E88E5),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    elevation: 0,
                    disabledBackgroundColor: Colors.grey[200],
                    disabledForegroundColor: Colors.grey[600],
                  ),
                  child: Text(L10n.of(context)!.login,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ),
              ),

              // 忘记密码
              TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const ForgotPasswordScreen(),
                  ),
                ),
                child: Text(
                  '忘记密码？',
                  style: TextStyle(
                    color: Colors.grey[500],
                    fontSize: 13,
                  ),
                ),
              ),

              SizedBox(height: 8),

              // 协议
              Row(
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: Checkbox(
                      value: _agreed,
                      onChanged: (v) => setState(() {
                        _agreed = v ?? false;
                        _loginProvider.setAgreed(_agreed);
                      }),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        text: L10n.of(context)!.agreePrefix,
                        style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                        children: [
                          TextSpan(
                            text: L10n.of(context)!.userAgreement,
                            style: TextStyle(color: Colors.blue[600]),
                          ),
                          TextSpan(
                            text: ' ',
                            style: TextStyle(color: Colors.grey[500]),
                          ),
                          TextSpan(
                            text: L10n.of(context)!.privacyPolicy,
                            style: TextStyle(color: Colors.blue[600]),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TextButton(
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const RegisterScreen()),
                      );
                    },
                    child: Text(L10n.of(context)!.newUser,
                      style: TextStyle(fontSize: 13, color: Color(0xFF1E88E5)),
                    ),
                  ),
                  Text('|', style: TextStyle(color: Colors.grey[300])),
                  TextButton(
                    onPressed: () {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(L10n.of(context)!.forgotPwdWip)),
                      );
                    },
                    child: Text(
                      '忘记密码',
                      style: TextStyle(fontSize: 13, color: Color(0xFF1E88E5)),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 8),
              Text(L10n.of(context)!.version,
                style: TextStyle(fontSize: 11, color: Colors.grey[400]),
              ),
            ],
          ),
        ),
      ),
    );
  }



  /// 语言切换弹窗
  void _showLanguagePicker(BuildContext context) {
    LanguageSelectorBottomSheet.show(context);
  }

  /// 开发者模式弹窗 — 连续点击 Logo 5 次触发
  Future<String?> _showDevDialog(BuildContext context) async {
    final ctl = TextEditingController(text: _serverCtl.text);
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('开发者模式'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('请输入 WebSocket 服务器地址', style: TextStyle(fontSize: 14)),
            SizedBox(height: 12),
            TextField(
              controller: ctl,
              decoration: InputDecoration(
                hintText: L10n.of(context)!.serverHint,
                border: OutlineInputBorder(),
                isDense: true,
              ),
              style: const TextStyle(fontSize: 14),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: Text(L10n.of(context)!.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ctl.text.trim()),
            child: const Text('确定', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    ctl.dispose();
    return url;
  }

  void _showCountryPicker() {
    showModalBottomSheet(
      context: context,
      builder: (_) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey[300],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(L10n.of(context)!.selectCountry,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
          const Divider(height: 1),
          SizedBox(
            height: 400,
            child: ListView(
              children: CountryCode.list
                  .map(
                    (c) => ListTile(
                      leading: Text(
                        c.flag,
                        style: const TextStyle(fontSize: 24),
                      ),
                      title: Text(c.name),
                      trailing: Text(
                        c.dial,
                        style: TextStyle(color: Colors.grey[500]),
                      ),
                      onTap: () {
                        setState(() {
                          _country = c;
                          _loginProvider.setCountryCode(c.dial);
                        });
                        Navigator.pop(context);
                      },
                    ),
                  )
                  .toList(),
            ),
          ),
        ],
      ),
    );
  }

  void _startCountdown() {
    Future.doWhile(() async {
      await Future.delayed(const Duration(seconds: 1));
      if (!mounted) return false;
      setState(() => _codeCountdown--);
      return _codeCountdown > 0;
    });
  }

  // ── 联系人与拨号 ──

  Widget _buildContacts(AppProvider p) {
    final contacts = p.onlineUsers.where((u) => u != p.phone).toList();
    return SafeArea(
      child: Column(
        children: [
          // 顶栏
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: Colors.green.withValues(alpha: 0.1),
                  child: Text(
                    p.phone!.substring(p.phone!.length - 2),
                    style: TextStyle(fontSize: 10, color: Colors.green[700]),
                  ),
                ),
                SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.phone ?? '',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Row(
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.green,
                          ),
                        ),
                        SizedBox(width: 4),
                        Text(L10n.of(context)!.online,
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.green[600],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                Spacer(),
                GestureDetector(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const HistoryScreen()),
                  ),
                  child: Icon(Icons.history, size: 20, color: Colors.grey[500]),
                ),
                SizedBox(width: 12),
                GestureDetector(
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SettingsScreen()),
                  ),
                  child: Icon(
                    Icons.settings,
                    size: 20,
                    color: Colors.grey[500],
                  ),
                ),
                SizedBox(width: 12),
                GestureDetector(
                  onTap: () => SystemNavigator.pop(),
                  child: Icon(
                    Icons.close,
                    size: 20,
                    color: Colors.grey[500],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),

          // 联系人列表
          Expanded(
            child: contacts.isEmpty
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.people_outline,
                        size: 64,
                        color: Colors.grey[200],
                      ),
                      SizedBox(height: 12),
                      Text(L10n.of(context)!.noContacts,
                        style: TextStyle(fontSize: 16, color: Colors.grey[400]),
                      ),
                      SizedBox(height: 4),
                      Text(L10n.of(context)!.noContactsDesc,
                        style: TextStyle(fontSize: 13, color: Colors.grey[300]),
                      ),
                    ],
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: contacts.length + 1,
                    separatorBuilder: (_, __) =>
                        const Divider(height: 1, indent: 72),
                    itemBuilder: (_, i) {
                      if (i == contacts.length) {
                        return ListTile(
                          leading: CircleAvatar(
                            backgroundColor: Colors.green.withValues(
                              alpha: 0.1,
                            ),
                            child: Icon(
                              Icons.person_add_alt,
                              size: 20,
                              color: Colors.green,
                            ),
                          ),
                          title: Text(L10n.of(context)!.newCall,
                            style: TextStyle(fontSize: 15, color: Colors.green),
                          ),
                          onTap: () => _showDialDialog(context),
                        );
                      }
                      final user = contacts[i];
                      return ListTile(
                        leading: CircleAvatar(
                          backgroundColor: Colors.blue.withValues(alpha: 0.1),
                          child: Text(
                            user.substring(user.length - 2),
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.blue[700],
                            ),
                          ),
                        ),
                        title: Text(
                          user,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        subtitle: Row(
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.green,
                              ),
                            ),
                            SizedBox(width: 4),
                            Text(L10n.of(context)!.online, style: TextStyle(fontSize: 12)),
                          ],
                        ),
                        trailing: IconButton(
                          icon: Icon(
                            Icons.phone,
                            color: Colors.green[400],
                            size: 22,
                          ),
                          onPressed: () {
                            context.read<CallProvider>().call(user);
                            _pushCallScreen();
                          },
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  void _showDialDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) {
        final phoneCtl = TextEditingController();
        return AlertDialog(
          title: Text(L10n.of(context)!.enterPeerPhone),
          content: TextField(
            controller: phoneCtl,
            autofocus: true,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              hintText: '+86 13800138000',
              prefixIcon: Icon(Icons.phone),
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(L10n.of(context)!.cancel),
            ),
            FilledButton.icon(
              onPressed: () {
                final phone = phoneCtl.text.trim();
                if (phone.isNotEmpty) {
                  Navigator.pop(ctx);
                  context.read<CallProvider>().call(phone);
                  _pushCallScreen();
                }
              },
              icon: Icon(Icons.call, size: 16),
              label: Text(L10n.of(context)!.call),
            ),
          ],
        );
      },
    );
  }

  void _pushCallScreen() {
    Navigator.push(
      context,
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => const CallScreen(),
        transitionsBuilder: (_, anim, __, child) => SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 1),
            end: Offset.zero,
          ).animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
          child: child,
        ),
        transitionDuration: const Duration(milliseconds: 400),
      ),
    );
  }

  @override
  void dispose() {
    _loginProvider.removeListener(_onLoginStateChanged);
    _phoneCtl.dispose();
    _codeCtl.dispose();
    _dialCtl.dispose();
    _serverCtl.dispose();
    super.dispose();
  }
}
