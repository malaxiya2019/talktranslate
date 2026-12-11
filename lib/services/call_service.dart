import 'dart:async';
import 'dart:core';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import '../models/call.dart';
import 'signaling_service.dart';
import 'ice_server_service.dart';
import 'overlay_service.dart';
import 'call_state_machine.dart';
import 'translation_pipeline.dart';
import 'call_stream_manager.dart';
import 'foreground_service.dart';
import 'audio_focus_manager.dart';
import 'subtitle_buffer.dart';

/// 通话协调层 — 组装 WebRTC + 信令 + 状态机 + 翻译管道
///
/// 不再直接管理状态或 STT/TTS，只做编排。
class CallService {
  final SignalingService _signal;
  final CallStateMachine _stateMachine = CallStateMachine();
  final TranslationPipeline pipeline = TranslationPipeline();
  final _subtitleBuffer = CallSubtitleBuffer();
  final CallStreamManager streamManager = CallStreamManager();
  Timer? _fgTimer;
  final _events = StreamController<Map<String, dynamic>>.broadcast();

  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  MediaStream? _remoteStream;
  String _callId = '';
  String? _peerPhone;

  DateTime? _callStartTime;
  String _formatDuration(Duration d) {
    final h = d.inHours.toString().padLeft(2, '0');
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h == '00' ? '$m:$s' : '$h:$m:$s';
  }

  // ── 公开访问 ──

  Stream<Map<String, dynamic>> get events => _events.stream;
  Stream<CallState> get onStateChange => _stateMachine.onStateChange;
  CallState get state => _stateMachine.state;
  CallState get status => _stateMachine.state; // 向后兼容

  MediaStream? get remoteStream => _remoteStream;
  String? get peerPhone => _peerPhone;
  int get pingMs => _signal.lastPingMs;

  // 字幕（UI 直接读）
  String _subtitle = '';
  String _subtitleTranslated = '';
  String _mySpeech = '';
  String _mySpeechTranslated = '';
  String get subtitle => _subtitle;
  String get subtitleTranslated => _subtitleTranslated;
  String get mySpeech => _mySpeech;
  String get mySpeechTranslated => _mySpeechTranslated;

  /// ICE 配置动态取自 IceServerService：
  /// 登录后包含服务端签发的短期 TURN 凭证，未配置时回落 STUN。
  Map<String, dynamic> get rtcConfig => {
    'iceServers': IceServerService().iceServers,
    'iceTransportPolicy': 'all',
    'sdpSemantics': 'unified-plan',
  };

  // ── ICE 观测 ──
  int _hostCandidates = 0;
  int _srflxCandidates = 0;
  int _relayCandidates = 0;
  bool _relayUsed = false;
  bool _everConnected = false;
  bool _summarySent = false;

  /// 本端候选类型统计 + 实际是否走中继（用于排查 NAT/防火墙问题）
  Map<String, dynamic> get iceStats => {
    'host': _hostCandidates,
    'srflx': _srflxCandidates,
    'relay': _relayCandidates,
    'relayUsed': _relayUsed,
    'turnConfigured': IceServerService().hasTurn,
  };

  /// 信令事件串行队列 — 保证 offer 处理完再处理后续 ICE，
  /// 避免异步回调并发导致 setRemoteDescription 前 addCandidate。
  Future<void> _signalChain = Future<void>.value();

  void _onSignalQueued(Map<String, dynamic> msg) {
    _signalChain = _signalChain.then((_) async {
      try {
        await _onSignal(msg);
      } catch (e) {
        _emitToast('信号异常');
      }
    });
  }

  CallService(this._signal) {
    _signal.events.listen(_onSignalQueued);
    _stateMachine.onTimeout = _onTimeout;
    _stateMachine.onStateChange.listen(_onStateChange);
    pipeline.onMySpeech = _onMySpeech;
    pipeline.onMySpeechPartial = _onMySpeechPartial;
    streamManager.onMySpeechComplete = (text, translated) {
      _onMySpeech(text, translated);
    };
    _setupOverlay();
  }

  // ── 状态机回调 ──

  void _onTimeout(CallState target, String message) {
    // 通知服务端清理呼叫：未接听 → 拒接；连接超时 → 挂断
    if (_callId.isNotEmpty) {
      if (message == '未接听') {
        _signal.reject(_callId);
      } else if (message == '连接超时') {
        _signal.hangup(_callId);
      }
    }
    _emitToast(message);
  }

  void _onStateChange(CallState newState) {
    _events.add({'type': 'status', 'state': newState.name});
    _persistSnapshot(newState);

    switch (newState) {
      case CallState.idle:
      case CallState.failed:
        _emitIceSummary(newState);
        _emitCallRecord();
        _cancelAllTimers();
        _cleanupMedia();
        OverlayService().hide();
        _signal.stopPing();
        AudioFocusManager().abandonFocus();
        ForegroundService().stop();
        break;
      case CallState.inCall:
        _callStartTime = DateTime.now();
        unawaited(pipeline.start());
        _fgTimer?.cancel();
        _fgTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          final dur = DateTime.now().difference(_callStartTime!);
          ForegroundService().update(_peerPhone ?? '通话中', _formatDuration(dur));
        });
        OverlayService().prepare(
          CallSession(
            peerName: _peerPhone ?? '未知',
            callId: _callId,
            startedAt: _callStartTime!,
          ),
        );
        _signal.startPing();
        AudioFocusManager().requestFocus();
        ForegroundService().start(_peerPhone ?? '通话中');
        break;
      case CallState.reconnecting:
        _startReconnect();
        OverlayService().updateState(CallState.reconnecting);
        break;
      default:
        break;
    }
  }

  // ── 断线重连 ──

  int _reconnectAttempt = 0;
  Timer? _reconnectTimer;
  static const _maxAttempts = 10;

  void _startReconnect() {
    _reconnectAttempt = 0;
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_reconnectAttempt >= _maxAttempts) {
      _emitToast('重连失败，通话已结束');
      _stateMachine.transition(CallState.failed);
      return;
    }

    final delay = Duration(
      seconds: [
        1,
        2,
        4,
        8,
        16,
        30,
        30,
        30,
        30,
        30,
      ][_reconnectAttempt.clamp(0, 9)],
    );

    _reconnectAttempt++;
    _reconnectTimer = Timer(delay, () async {
      if (_stateMachine.state != CallState.reconnecting) return;
      _emitToast('正在重连 (${_reconnectAttempt}/$_maxAttempts)...');
      final ok = await _signal.reconnect();
      if (ok && _stateMachine.state == CallState.reconnecting) {
        _emitToast("重连成功");
        _replaySubtitleBuffer();
        await _restartIce();
        _stateMachine.transition(CallState.inCall);
      } else if (_stateMachine.state == CallState.reconnecting) {
        _scheduleReconnect();
      }
    });
  }

  void _cancelAllTimers() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _fgTimer?.cancel();
    _fgTimer = null;
    _reconnectAttempt = 0;
  }

  Future<void> _restartIce() async {
    if (_pc == null) return;
    try {
      final offer = await _pc!.createOffer({'offerToReceiveAudio': true});
      await _pc!.setLocalDescription(offer);
      if (_peerPhone != null) {
        _signal.sendOffer(_callId, offer.sdp ?? '', _peerPhone!);
      }
    } catch (e) {
      _emitToast('ICE 重启失败');
    }
  }

  // ── Overlay ──

  void _setupOverlay() {
    OverlayService().onAction = (action) {
      switch (action) {
        case 'open':
          OverlayService().bringToForeground();
          break;
        case 'hangup':
          hangup();
          break;
      }
    };
  }

  void enterBackgroundMode() {
    OverlayService().show();
  }

  /// 立即停止目前朗讀（語音打斷 / UI 按鈕）。
  Future<void> interruptSpeaking() => pipeline.interruptSpeaking();

  // ── WebRTC ──

  Future<MediaStream> getLocalStream() async {
    if (_localStream != null) return _localStream!;
    _localStream = await navigator.mediaDevices.getUserMedia({
      'audio': true,
      'video': false,
    });
    return _localStream!;
  }

  Future<RTCPeerConnection> createPC() async {
    _hostCandidates = 0;
    _srflxCandidates = 0;
    _relayCandidates = 0;
    _relayUsed = false;

    _pc = await createPeerConnection(rtcConfig);
    (await getLocalStream()).getTracks().forEach(
      (t) => _pc?.addTrack(t, _localStream!),
    );

    _pc!.onIceCandidate = (c) {
      final raw = c.candidate ?? '';
      if (raw.contains(' typ host')) {
        _hostCandidates++;
      } else if (raw.contains(' typ srflx')) {
        _srflxCandidates++;
      } else if (raw.contains(' typ relay')) {
        _relayCandidates++;
      }
      if (_callId.isNotEmpty) {
        _signal.sendIce(_callId, c.toMap(), _peerPhone ?? '');
      }
    };
    _pc!.onTrack = (e) {
      _remoteStream = e.streams[0];
      _events.add({'type': 'remote_stream'});
    };
    _pc!.onConnectionState = (s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _everConnected = true;
        unawaited(_detectRelayUsage());
      }
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected &&
          _stateMachine.state == CallState.inCall) {
        _stateMachine.transition(CallState.reconnecting);
      }
    };
    return _pc!;
  }

  /// 读取选中候选对，判断媒体是否实际走 TURN 中继
  Future<void> _detectRelayUsage() async {
    final pc = _pc;
    if (pc == null) return;
    try {
      final reports = await pc.getStats();
      StatsReport? selected;
      for (final report in reports) {
        if (report.type == 'candidate-pair' &&
            report.values['state'] == 'succeeded' &&
            (report.values['nominated'] == true ||
                report.values['selected'] == true)) {
          selected = report;
          break;
        }
      }
      if (selected == null) return;

      final localId = selected.values['localCandidateId'];
      if (localId == null) return;
      for (final report in reports) {
        if (report.id == localId) {
          _relayUsed = report.values['candidateType'] == 'relay';
          break;
        }
      }
      _events.add({'type': 'ice_stats', ...iceStats});
    } catch (_) {
      // getStats 在部分 ROM 上可能不可用，不影响通话
    }
  }

  // ── 呼叫生命周期 ──

  Future<void> call(String phone) async {
    if (_stateMachine.state != CallState.idle) return;
    _peerPhone = phone;
    _summarySent = false;
    _everConnected = false;
    _stateMachine.transition(CallState.connecting);
    try {
      await getLocalStream();
      await createPC();
      _signal.call(phone);
    } catch (e) {
      _emitToast('呼叫失败');
      _stateMachine.transition(CallState.failed);
    }
  }

  void incoming(String callId, String from) {
    _callId = callId;
    _peerPhone = from;
    _summarySent = false;
    _everConnected = false;
    _stateMachine.transition(CallState.ringing);
  }

  Future<void> accept() async {
    if (_stateMachine.state != CallState.ringing) return;
    _stateMachine.transition(CallState.connecting);
    try {
      await getLocalStream();
      _pc = await createPC();
      final offer = await _pc!.createOffer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': false,
      });
      await _pc!.setLocalDescription(offer);
      _signal.sendOffer(_callId, offer.sdp ?? '', _peerPhone ?? '');
    } catch (e) {
      _emitToast('接听失败');
      _stateMachine.transition(CallState.failed);
    }
  }

  Future<void> reject() async {
    if (_callId.isNotEmpty) _signal.reject(_callId);
    _stateMachine.transition(CallState.idle);
  }

  Future<void> hangup() async {
    if (_stateMachine.state == CallState.idle) return;
    pipeline.stop();
    if (_callId.isNotEmpty) _signal.hangup(_callId);
    _emitCallRecord();
    _stateMachine.reset();
  }

  // ── 信令处理 ──

  Future<void> _onSignal(Map<String, dynamic> msg) async {
    switch (msg['type']) {
      case 'calling':
      case 'ringing':
        // 服务端在呼叫建立时返回 calling；收下 callId 供后续挂断/协商使用
        _callId = msg['callId'] as String;
        _events.add({'type': 'status', 'state': _stateMachine.state.name});
        break;

      case 'accepted':
        // 被叫已接听。SDP Offer 由被叫随后发送，主叫在此只等待，
        // 不再自行创建 Offer，避免双方同时 Offer（glare）。
        _callId = msg['callId'] as String;
        if (msg['from'] is String) _peerPhone = msg['from'] as String;
        _events.add({'type': 'status', 'state': _stateMachine.state.name});
        break;

      case 'rejected':
        _emitToast('对方已拒接');
        _stateMachine.reset();
        break;

      case 'call_failed':
        final reason = msg['reason'];
        _emitToast(reason == 'offline' ? '对方不在线' : '呼叫失败');
        _stateMachine.reset();
        break;

      case 'offer':
        if (msg['sdp'] == null) break;
        if (msg['from'] is String) _peerPhone = msg['from'] as String;
        if (_pc == null) {
          _emitToast('通话未就绪');
          break;
        }
        await _pc!.setRemoteDescription(
          RTCSessionDescription(msg['sdp'] as String, 'offer'),
        );
        final answer = await _pc!.createAnswer();
        await _pc!.setLocalDescription(answer);
        if (_peerPhone != null) {
          _signal.sendAnswer(_callId, answer.sdp ?? '', _peerPhone!);
        }
        if (_stateMachine.state != CallState.inCall) {
          _stateMachine.transition(CallState.inCall);
        }
        break;

      case 'answer':
        if (msg['sdp'] == null) break;
        await _pc?.setRemoteDescription(
          RTCSessionDescription(msg['sdp'] as String, 'answer'),
        );
        if (_stateMachine.state == CallState.connecting) {
          _stateMachine.transition(CallState.inCall);
        }
        break;

      case 'ice':
        if (_pc != null &&
            msg['candidate'] != null &&
            msg['candidate'] is Map) {
          final c = msg['candidate'] as Map;
          await _pc!.addCandidate(
            RTCIceCandidate(
              (c['candidate'] as String?) ?? '',
              (c['sdpMid'] as String?) ?? '',
              (c['sdpMLineIndex'] as int?) ?? 0,
            ),
          );
        }
        break;

      case 'subtitle':
        _subtitleBuffer.push(SubtitleEntry(
            text: msg["text"] as String? ?? "",
            translated: msg["translated"] as String? ?? "",
            timestamp: DateTime.now(),
            isLocal: false,
          ));
        _subtitle = msg["text"] as String;
        _subtitleTranslated = (msg['translated'] as String?) ?? '';
        _events.add({
          'type': 'subtitle',
          'text': _subtitle,
          'translated': _subtitleTranslated,
        });
        OverlayService().updateSubtitle(_subtitle, _subtitleTranslated);
        if (_subtitleTranslated.isNotEmpty) {
          pipeline.speak(_subtitleTranslated);
        }
        break;

      case 'hangup':
        _emitToast('对方已挂断');
        hangup();
        break;

      case 'disconnected':
        if (_stateMachine.state == CallState.inCall) {
          _stateMachine.transition(CallState.reconnecting);
        } else if (_stateMachine.isCallActive) {
          _emitToast('连接断开');
          _stateMachine.transition(CallState.failed);
        }
        break;
      default:
        break;
    }
  }

  // ── 通话记录 ──

  /// 通話結束時上報一次 ICE/質量摘要（去重，避免 reset 重複觸發）
  void _emitIceSummary(CallState state) {
    if (_summarySent || _peerPhone == null) return;
    _summarySent = true;
    final duration = _callStartTime == null
        ? 0
        : DateTime.now().difference(_callStartTime!).inSeconds;
    _events.add({
      'type': 'ice_summary',
      'callId': _callId,
      'peer': _peerPhone,
      'state': state.name,
      'connected': _everConnected,
      'durationSec': duration,
      ...iceStats,
    });
  }

  void _emitCallRecord() {
    if (_callStartTime == null || _peerPhone == null) {
      _callStartTime = null;
      return;
    }
    final duration = DateTime.now().difference(_callStartTime!).inSeconds;
    _events.add({
      'type': 'call_record',
      'peer': _peerPhone,
      'startTime': _callStartTime!.toIso8601String(),
      'duration': duration,
      'transcript': _subtitleTranslated,
    });
    _callStartTime = null;
  }

  // ── 状态快照 (Session Restore) ──

  void _persistSnapshot(CallState state) {
    if (_peerPhone == null) return;
    if (state == CallState.idle) {
      _events.add({'type': 'snapshot_clear'});
      return;
    }
    _events.add({
      'type': 'snapshot',
      'snapshot': CallSnapshot(
        sessionId: _callId.isNotEmpty
            ? _callId
            : DateTime.now().millisecondsSinceEpoch.toString(),
        state: state,
        peerId: _peerPhone!,
        timestamp: DateTime.now(),
      ).toJson(),
    });
  }

  /// 从快照恢复通话状态 — 由 AppProvider 启动时调用
  Future<void> resume(CallSnapshot snapshot) async {
    _peerPhone = snapshot.peerId;
    _callId = snapshot.sessionId;
    _stateMachine.transition(snapshot.state);
    _emitToast('正在恢复通话...');

    // 重连信令
    final ok = await _signal.reconnect();
    if (!ok) {
      _emitToast('恢复失败');
      _stateMachine.reset();
      return;
    }

    // 重连 WebRTC
    await getLocalStream();
    await createPC();
    await _restartIce();

    _emitToast('通话已恢复');
  }

  // ── 清理 ──

  /// 断线重连后回放字幕缓存，避免冷启动空白
  /// 静默恢复，不打扰用户
  void _replaySubtitleBuffer() {
    final entries = _subtitleBuffer.drain();
    if (entries.isEmpty) return;
    for (final entry in entries) {
      _events.add({
        'type': 'subtitle',
        'text': entry.text,
        'translated': entry.translated,
      });
      OverlayService().updateSubtitle(entry.text, entry.translated);
    }
  }


  void _cleanupMedia() {
    pipeline.stop();
    unawaited(pipeline.interruptSpeaking());
    _pc?.close();
    _pc = null;
    _localStream?.getTracks().forEach((t) => t.stop());
    _localStream = null;
    _remoteStream = null;
    _subtitle = '';
    _subtitleTranslated = '';
    _mySpeech = '';
    _mySpeechTranslated = '';
    _callId = '';
    _peerPhone = null;
  }

  /// 本端翻译的串流中间结果 → 只更新本地字幕，不发给对端。
  /// 以 80ms 节流通知，避免 LLM 逐字输出造成 UI 過度重建。
  DateTime _lastPartialAt = DateTime.fromMillisecondsSinceEpoch(0);

  void _onMySpeechPartial(String text, String translated) {
    _mySpeech = text;
    _mySpeechTranslated = translated;

    final now = DateTime.now();
    if (now.difference(_lastPartialAt).inMilliseconds < 80) return;
    _lastPartialAt = now;

    _events.add({
      'type': 'my_speech_partial',
      'text': text,
      'translated': translated,
    });
  }

  /// 本端语音识别结果 → 更新字幕 + 发送给对面
  void _onMySpeech(String text, String translated) {
    _mySpeech = text;
    _mySpeechTranslated = translated;
    _events.add({'type': 'my_speech', 'text': text});
    if (_callId.isNotEmpty && _peerPhone != null) {
      _signal.sendSubtitle(_callId, text, translated, _peerPhone!);
    }
  }

  void _emitToast(String message) {
    _events.add({'type': 'toast', 'message': message});
  }

  void dispose() {
    _stateMachine.dispose();
    pipeline.dispose();
    _events.close();
  }
}
