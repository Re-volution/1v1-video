import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'e2ee.dart';
import 'server_url.dart';
import 'windows_audio.dart';
import 'windows_camera.dart';

class Resolution {
  const Resolution(this.key, this.label, this.width, this.height, this.bitrate, this.fps);

  final String key;
  final String label;
  final int width;
  final int height;
  final int bitrate;
  final int fps;
}

const resolutions = <Resolution>[
  Resolution('1080', '1080p · 较清晰', 1920, 1080, 2500000, 30),
  Resolution('720', '720p · 标准', 1280, 720, 1200000, 30),
  Resolution('480', '480p · 省流量', 854, 480, 600000, 24),
  Resolution('360', '360p · 更省', 640, 360, 350000, 24),
  Resolution('240', '240p · 最低', 426, 240, 180000, 15),
];

Resolution resolutionOf(String key) {
  return resolutions.firstWhere((item) => item.key == key, orElse: () => resolutions[1]);
}

class MediaDevice {
  const MediaDevice(this.id, this.label);

  final String id;
  final String label;
}

class CallSession extends ChangeNotifier {
  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();

  bool renderersReady = false;
  bool inCall = false;
  bool joining = false;
  bool micOn = true;
  bool camOn = true;
  bool chromeHidden = false;
  bool relayWanted = false;
  bool forceRelay = false;
  String resolutionKey = '720';
  String status = '正在连接';
  String statusMode = 'wait';
  String waitTitle = '正在连接';
  String waitDesc = '';
  String roomId = '';
  String peerName = '';
  String? toast;
  String durationText = '00:00';
  bool showDuration = false;
  bool canRetry = false;
  List<MediaDevice> cameras = const [];
  List<MediaDevice> mics = const [];
  String cameraId = '';
  String micId = '';
  bool mirrorLocal = true;

  SecretKey? _mediaKey;
  Uint8List? _rawKey;
  KeyProvider? _keyProvider;
  final List<FrameCryptor> _cryptors = [];
  WebSocketChannel? _socket;
  StreamSubscription<dynamic>? _socketSub;
  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  MediaStream? _remoteStream;
  final List<RTCIceCandidate> _pendingIce = [];
  final List<Map<String, dynamic>> _inbox = [];
  bool _pumping = false;
  bool _active = false;
  bool _keyReady = false;
  String _pendingHello = '';
  Timer? _ping;
  Timer? _keyTimer;
  Timer? _duration;
  Timer? _toastTimer;
  DateTime? _startedAt;
  int _generation = 0;
  Uri? _server;
  String _name = '';
  List<Map<String, dynamic>>? _relayIce;
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  Future<void> prepareRenderers() async {
    if (renderersReady) return;
    await localRenderer.initialize();
    await remoteRenderer.initialize();
    renderersReady = true;
  }

  Future<String?> join({
    required Uri server,
    required String room,
    required String secret,
    required String name,
    required bool relay,
    required String resolution,
  }) async {
    if (joining) return null;
    joining = true;
    notifyListeners();
    _generation += 1;
    final generation = _generation;
    try {
      await prepareRenderers();
      await _askPermissions();
      _server = server;
      _name = name;
      roomId = room;
      relayWanted = relay;
      resolutionKey = resolutionOf(resolution).key;
      _mediaKey = await deriveCallKey(secret, room);
      _rawKey = await exportKeyBytes(_mediaKey!);
      await _openKeyProvider();
      await _startMedia();
      if (generation != _generation) return null;
      inCall = true;
      _active = true;
      micOn = true;
      camOn = true;
      chromeHidden = false;
      canRetry = false;
      showDuration = false;
      durationText = '00:00';
      _setWait('正在连接', '正在进入房间');
      _setStatus('正在连接', 'wait');
      notifyListeners();
      _connect();
      return null;
    } catch (err) {
      await _releaseMedia();
      _wipeKey();
      inCall = false;
      _active = false;
      return _mediaError(err);
    } finally {
      joining = false;
      notifyListeners();
    }
  }

  Future<void> hangUp() async {
    _send({'type': 'leave'});
    await _leaveCall();
  }

  Future<void> retry() async {
    if (!_active || _server == null) return;
    canRetry = false;
    _setWait('正在连接', '正在重新进入房间');
    notifyListeners();
    _connect();
  }

  void toggleChrome() {
    if (waitTitle.isNotEmpty && !_live) return;
    chromeHidden = !chromeHidden;
    notifyListeners();
  }

  bool get _live => statusMode == 'live';

  Future<void> toggleMic() async {
    final tracks = _localStream?.getAudioTracks() ?? const <MediaStreamTrack>[];
    if (tracks.isEmpty) {
      _toast('没有可用的麦克风');
      return;
    }
    micOn = !micOn;
    for (final track in tracks) {
      track.enabled = micOn;
    }
    notifyListeners();
  }

  Future<void> toggleCam() async {
    final tracks = _localStream?.getVideoTracks() ?? const <MediaStreamTrack>[];
    if (tracks.isEmpty) {
      _toast('没有可用的摄像头');
      return;
    }
    camOn = !camOn;
    for (final track in tracks) {
      track.enabled = camOn;
    }
    notifyListeners();
  }

  Future<void> setResolution(String key) async {
    resolutionKey = resolutionOf(key).key;
    notifyListeners();
    await _applyUploadLimit();
  }

  Future<void> useCamera(String deviceId) async {
    if (deviceId.isEmpty || deviceId == cameraId || _localStream == null) return;
    final previousId = cameraId;
    if (await _switchCamera(deviceId)) return;
    await _stopLocalVideoTracks();
    if (await _switchCamera(deviceId)) return;
    if (previousId.isNotEmpty) {
      await _switchCamera(previousId);
    }
    _toast('无法切换到这个摄像头');
  }

  Future<bool> _switchCamera(String deviceId) async {
    MediaStreamTrack? next;
    try {
      next = await _openVideoTrack(deviceId);
      await _swapLocalVideo(next, deviceId);
      return true;
    } catch (_) {
      if (next != null) {
        try {
          await next.stop();
        } catch (_) {}
      }
      return false;
    }
  }

  Future<MediaStreamTrack> _openVideoTrack(String deviceId) async {
    final opened = await navigator.mediaDevices.getUserMedia({
      'audio': false,
      'video': await _videoConstraints(deviceId),
    });
    final tracks = opened.getVideoTracks();
    if (tracks.isEmpty) {
      for (final track in opened.getTracks()) {
        await track.stop();
      }
      throw StateError('no-video');
    }
    final next = tracks.first;
    for (final track in opened.getTracks()) {
      if (track.id != next.id) await track.stop();
    }
    final actual = next.getSettings()['deviceId']?.toString() ?? '';
    if (actual.isNotEmpty && actual != deviceId) {
      await next.stop();
      throw StateError('wrong-camera');
    }
    next.enabled = camOn;
    return next;
  }

  Future<void> _swapLocalVideo(MediaStreamTrack next, String deviceId) async {
    final stream = _localStream;
    if (stream == null) throw StateError('no-stream');
    await _stopLocalVideoTracks();
    await stream.addTrack(next);
    final sender = await _sender('video');
    if (sender != null) {
      await sender.replaceTrack(next);
    } else if (_pc != null) {
      await _pc!.addTrack(next, stream);
      await _attachSendCryptors();
    }
    final actual = next.getSettings()['deviceId']?.toString() ?? '';
    cameraId = actual.isNotEmpty ? actual : deviceId;
    mirrorLocal = _looksFront(_labelOf(cameras, cameraId));
    localRenderer.srcObject = stream;
    await _applyUploadLimit();
    notifyListeners();
  }

  Future<void> _stopLocalVideoTracks() async {
    final stream = _localStream;
    if (stream == null) return;
    for (final track in List<MediaStreamTrack>.from(stream.getVideoTracks())) {
      await stream.removeTrack(track);
      await track.stop();
    }
  }

  Future<void> flipCamera() async {
    if (cameras.length < 2) return;
    final index = cameras.indexWhere((item) => item.id == cameraId);
    final next = cameras[(index + 1) % cameras.length];
    await useCamera(next.id);
  }

  Future<void> useMic(String deviceId) async {
    if (deviceId.isEmpty || deviceId == micId || _localStream == null) return;
    try {
      final opened = await navigator.mediaDevices.getUserMedia({
        'audio': _audioConstraints(deviceId),
        'video': false,
      });
      final next = opened.getAudioTracks().first;
      next.enabled = micOn;
      final current = _localStream!.getAudioTracks();
      for (final track in current) {
        await _localStream!.removeTrack(track);
        await track.stop();
      }
      await _localStream!.addTrack(next);
      final sender = await _sender('audio');
      if (sender != null) {
        await sender.replaceTrack(next);
      } else if (_pc != null) {
        await _pc!.addTrack(next, _localStream!);
        await _attachSendCryptors();
      }
      micId = deviceId;
      await _applyWindowsAudioDevices();
      _toast('已改用「${_labelOf(mics, deviceId)}」');
      notifyListeners();
    } catch (_) {
      _toast('无法切换到这个麦克风');
    }
  }

  void clearToast() {
    toast = null;
  }

  Future<void> _askPermissions() async {
    if (kIsWeb) return;
    if (!(Platform.isAndroid || Platform.isIOS)) return;
    final camera = await Permission.camera.request();
    final mic = await Permission.microphone.request();
    if (!camera.isGranted || !mic.isGranted) {
      throw StateError('permission');
    }
  }

  Future<void> _openKeyProvider() async {
    final raw = _rawKey;
    if (raw == null) throw StateError('no-key');
    _keyProvider = await frameCryptorFactory.createDefaultKeyProvider(
      KeyProviderOptions(
        sharedKey: true,
        ratchetSalt: Uint8List.fromList(utf8.encode('1v1-video-frame-v1')),
        ratchetWindowSize: 16,
        failureTolerance: -1,
      ),
    );
    await _keyProvider!.setSharedKey(key: raw);
  }

  Future<void> _startMedia() async {
    await _releaseMedia();
    MediaStream? audioStream;
    MediaStream? videoStream;
    Object? lastError;
    var defaultCameraFailed = false;

    final preferredMic = await _preferredMicId();
    try {
      final both = await navigator.mediaDevices.getUserMedia({
        'audio': _audioConstraints(preferredMic),
        'video': await _videoConstraints(null),
      });
      audioStream = both;
      if (both.getVideoTracks().isEmpty) {
        videoStream = null;
      }
    } catch (err) {
      lastError = err;
      defaultCameraFailed = true;
    }

    if (audioStream == null || audioStream.getAudioTracks().isEmpty) {
      audioStream = await _openAudio(preferredMic);
      if (audioStream == null) {
        lastError ??= StateError('audio');
      }
    }

    if (audioStream == null || audioStream.getVideoTracks().isEmpty) {
      final devices = await _safeDevices();
      final videos = devices.where((item) => item.kind == 'videoinput' && item.deviceId.isNotEmpty).toList()
        ..sort((a, b) => (_looksVirtual(b.label) ? 1 : 0) - (_looksVirtual(a.label) ? 1 : 0));
      for (final device in videos) {
        try {
          videoStream = await navigator.mediaDevices.getUserMedia({
            'audio': false,
            'video': await _videoConstraints(device.deviceId, label: device.label),
          });
          break;
        } catch (err) {
          lastError = err;
        }
      }
    }

    final audioTracks = audioStream?.getAudioTracks() ?? const <MediaStreamTrack>[];
    final videoTracks = videoStream?.getVideoTracks() ?? audioStream?.getVideoTracks() ?? const <MediaStreamTrack>[];
    if (audioTracks.isEmpty && videoTracks.isEmpty) {
      throw lastError ?? StateError('media');
    }

    final stream = await createLocalMediaStream('local');
    for (final track in audioTracks) {
      await stream.addTrack(track);
    }
    for (final track in videoTracks) {
      await stream.addTrack(track);
    }
    _localStream = stream;
    localRenderer.srcObject = stream;
    final video = stream.getVideoTracks();
    cameraId = video.isEmpty ? '' : (video.first.getSettings()['deviceId']?.toString() ?? '');
    final audio = stream.getAudioTracks();
    micId = audio.isEmpty ? '' : (audio.first.getSettings()['deviceId']?.toString() ?? '');
    mirrorLocal = video.isEmpty ? false : _looksFront(video.first.label ?? '');
    await _applyWindowsAudioDevices();
    await _refreshDevices();
    if (video.isEmpty) {
      _toast(defaultCameraFailed ? '摄像头打不开，已改为语音通话' : '没有摄像头，已改为语音通话');
    } else if (defaultCameraFailed && videoStream != null) {
      _toast('默认摄像头打不开，已改用另一个摄像头');
    }
  }

  Future<String> _preferredMicId() async {
    if (micId.isNotEmpty) return micId;
    return WindowsAudio.defaultInput();
  }

  Future<MediaStream?> _openAudio(String preferredMic) async {
    final fallback = await WindowsAudio.defaultInput();
    final attempts = <String>[
      if (preferredMic.isNotEmpty) preferredMic,
      if (fallback.isNotEmpty) fallback,
      '',
    ];
    final seen = <String>{};
    for (final id in attempts) {
      if (!seen.add(id)) continue;
      try {
        final opened = await navigator.mediaDevices.getUserMedia({
          'audio': _audioConstraints(id),
          'video': false,
        });
        if (opened.getAudioTracks().isNotEmpty) return opened;
        for (final track in opened.getTracks()) {
          await track.stop();
        }
      } catch (_) {}
    }
    return null;
  }

  Map<String, dynamic> _audioConstraints(String deviceId) {
    return {
      'echoCancellation': true,
      'noiseSuppression': true,
      if (deviceId.isNotEmpty) 'deviceId': deviceId,
      // Windows 录音设备只认 optional.sourceId；deviceId 在音频约束里会被当成播放设备。
      if (deviceId.isNotEmpty)
        'optional': [
          {'sourceId': deviceId},
        ],
    };
  }

  Future<void> _applyWindowsAudioDevices() async {
    if (kIsWeb || !Platform.isWindows) return;
    final input = micId.isNotEmpty ? micId : await WindowsAudio.defaultInput();
    if (input.isNotEmpty) {
      try {
        await Helper.selectAudioInput(input);
      } catch (_) {}
    }
    final output = await WindowsAudio.defaultOutput();
    if (output.isEmpty) return;
    try {
      await Helper.selectAudioOutput(output);
    } catch (_) {}
  }

  Future<Map<String, dynamic>> _videoConstraints(String? deviceId, {String? label}) async {
    final size = resolutionOf(resolutionKey);
    var width = size.width;
    var height = size.height;
    var fps = size.fps;
    final cameraLabel = label ?? (deviceId == null ? '' : _labelOf(cameras, deviceId));
    if (!kIsWeb && Platform.isWindows && deviceId != null && deviceId.isNotEmpty) {
      final format = await WindowsCamera.captureFormat(deviceId: deviceId, label: cameraLabel);
      if (format != null) {
        // OBS 这类虚拟摄像头只按自己当前的画布出图。按 720p 去开会得到黑帧。
        width = format.width;
        height = format.height;
        fps = format.fps;
      }
    }
    return {
      'width': width,
      'height': height,
      'frameRate': fps,
      if (deviceId != null && deviceId.isNotEmpty) 'deviceId': deviceId,
      // Windows 和 Linux 的 flutter_webrtc 只认 optional.sourceId，不认 deviceId。
      if (deviceId != null && deviceId.isNotEmpty)
        'optional': [
          {'sourceId': deviceId},
        ],
      if (deviceId == null) 'facingMode': 'user',
    };
  }

  Future<List<MediaDeviceInfo>> _safeDevices() async {
    try {
      return await navigator.mediaDevices.enumerateDevices();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _refreshDevices() async {
    final devices = await _safeDevices();
    cameras = [
      for (final device in devices)
        if (device.kind == 'videoinput' && device.deviceId.isNotEmpty)
          MediaDevice(device.deviceId, device.label.isNotEmpty ? device.label : '摄像头'),
    ];
    mics = [
      for (final device in devices)
        if (device.kind == 'audioinput' && device.deviceId.isNotEmpty)
          MediaDevice(device.deviceId, device.label.isNotEmpty ? device.label : '麦克风'),
    ];
    notifyListeners();
  }

  Future<void> _releaseMedia() async {
    if (renderersReady) localRenderer.srcObject = null;
    final stream = _localStream;
    _localStream = null;
    if (stream == null) return;
    for (final track in stream.getTracks()) {
      await track.stop();
    }
    await stream.dispose();
  }

  void _connect() {
    _closeSocket();
    final server = _server;
    if (server == null) return;
    final client = HttpClient()
      ..badCertificateCallback = (cert, host, port) => host == server.host;
    final channel = IOWebSocketChannel.connect(
      signalingUri(server),
      customClient: client,
    );
    _socket = channel;
    channel.ready.then((_) {
      if (_socket != channel || !_active) return;
      _send({'type': 'join', 'room': roomId, 'name': _name, 'relay': relayWanted});
      _ping?.cancel();
      _ping = Timer.periodic(const Duration(seconds: 15), (_) => _send({'type': 'ping'}));
    }).catchError((Object _) {
      if (_socket != channel) return;
      _toast('连不上服务器');
      _setStatus('连接失败', 'bad');
    });
    _socketSub = channel.stream.listen(
      (event) {
        if (_socket != channel) return;
        try {
          final decoded = jsonDecode(event as String);
          if (decoded is Map<String, dynamic>) {
            _inbox.add(decoded);
            unawaited(_pump());
          }
        } catch (_) {}
      },
      onError: (_) {
        if (_socket != channel || !_active) return;
        _toast('信令连接失败');
      },
      onDone: () {
        if (_socket != channel || !_active) return;
        _setStatus('连接已断开', 'bad');
        _toast('和服务器断开了');
      },
    );
  }

  void _send(Map<String, Object?> payload) {
    final socket = _socket;
    if (socket == null) return;
    socket.sink.add(jsonEncode(payload));
  }

  Future<void> _sendSecret(Map<String, Object?> inner) async {
    final key = _mediaKey;
    if (key == null) return;
    _send({'type': 'cipher', 'payload': await encryptJson(key, inner)});
  }

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    while (_inbox.isNotEmpty) {
      final message = _inbox.removeAt(0);
      await _handle(message);
    }
    _pumping = false;
  }

  Future<void> _handle(Map<String, dynamic> message) async {
    if (!_active) return;
    try {
      var current = message;
      if (current['type'] == 'cipher') {
        final key = _mediaKey;
        if (key == null) return;
        try {
          current = await decryptJson(key, current['payload'] as String? ?? '');
        } catch (_) {
          await _rejectKey();
          return;
        }
      }
      switch (current['type']) {
        case 'key-mismatch':
          _toast('两边的私钥不一致');
          await _leaveCall();
        case 'hello':
          _keyReady = true;
          _keyTimer?.cancel();
          await _sendSecret({'type': 'hello-ack', 'nonce': current['nonce']});
          _setWait(
            forceRelay ? '正在经中心服接通' : '正在接通',
            forceRelay ? '音视频由服务器转发' : '正在呼叫$peerName',
          );
          await _setupPc();
        case 'hello-ack':
          if (current['nonce'] != _pendingHello) {
            await _rejectKey();
            return;
          }
          _keyReady = true;
          _keyTimer?.cancel();
          _setWait(
            forceRelay ? '正在经中心服接通' : '正在接通',
            forceRelay ? '音视频由服务器转发' : '正在呼叫$peerName',
          );
          await _setupPc();
          final offer = await _pc!.createOffer();
          if (!_active) return;
          await _pc!.setLocalDescription(offer);
          await _sendSecret({
            'type': 'offer',
            'sdp': {'type': offer.type, 'sdp': offer.sdp},
          });
        case 'waiting':
          peerName = '';
          _keyReady = false;
          _setStatus('等待对方加入', 'wait');
          _setWait('等待对方加入', '把房间号和同一串私钥发给对方');
        case 'matched':
          peerName = (current['peerName'] as String?)?.trim().isNotEmpty == true
              ? current['peerName'] as String
              : '对方';
          final ice = current['iceServers'];
          forceRelay = current['relay'] == true && ice is List;
          _relayIce = forceRelay
              ? [
                  for (final item in ice)
                    if (item is Map) Map<String, dynamic>.from(item),
                ]
              : null;
          if (current['relay'] == true && !forceRelay) {
            _toast('中心服转发还没准备好，这次仍尝试直连');
          } else if (forceRelay && !relayWanted) {
            _toast('这次经中心服转发');
          }
          canRetry = false;
          _keyReady = false;
          _setWait('正在核对私钥', '两边的私钥必须完全一致');
          _setStatus('正在核对私钥', 'wait');
          _armKeyTimer();
          if (current['initiator'] == true) {
            _pendingHello = newNonce();
            await _sendSecret({'type': 'hello', 'nonce': _pendingHello});
          }
        case 'offer':
          await _acceptOffer(Map<String, dynamic>.from(current['sdp'] as Map));
        case 'answer':
          final pc = _pc;
          if (pc == null) return;
          final sdp = Map<String, dynamic>.from(current['sdp'] as Map);
          await pc.setRemoteDescription(RTCSessionDescription(sdp['sdp'] as String?, sdp['type'] as String?));
          await _flushIce();
        case 'ice':
          final raw = current['candidate'];
          if (raw is! Map) return;
          final candidate = RTCIceCandidate(
            raw['candidate'] as String?,
            raw['sdpMid'] as String?,
            raw['sdpMLineIndex'] as int?,
          );
          final pc = _pc;
          if (pc == null || !await _hasRemoteDescription(pc)) {
            _pendingIce.add(candidate);
            return;
          }
          await pc.addCandidate(candidate);
        case 'peer-left':
          peerName = '';
          _keyTimer?.cancel();
          _keyReady = false;
          await _closePc();
          _stopDuration();
          canRetry = false;
          _setStatus('对方已离开', 'wait');
          _setWait('对方已离开', '房间还在，对方重新进入后会自动接通');
        case 'full':
          _toast('这个房间已经有两个人');
          await _leaveCall();
        case 'error':
          _toast(current['message'] as String? ?? '出错了');
          await _leaveCall();
      }
      notifyListeners();
    } catch (err) {
      if (!_active) return;
      _toast('通话协商失败');
    }
  }

  Future<bool> _hasRemoteDescription(RTCPeerConnection pc) async {
    try {
      return await pc.getRemoteDescription() != null;
    } catch (_) {
      return false;
    }
  }

  Future<void> _acceptOffer(Map<String, dynamic> sdp) async {
    if (_pc == null) await _setupPc();
    final pc = _pc!;
    final signaling = pc.signalingState;
    if (signaling != null && signaling != RTCSignalingState.RTCSignalingStateStable) {
      await pc.setLocalDescription(RTCSessionDescription(null, 'rollback'));
    }
    await pc.setRemoteDescription(RTCSessionDescription(sdp['sdp'] as String?, sdp['type'] as String?));
    if (!_active) return;
    await _flushIce();
    final answer = await pc.createAnswer();
    await pc.setLocalDescription(answer);
    await _sendSecret({
      'type': 'answer',
      'sdp': {'type': answer.type, 'sdp': answer.sdp},
    });
  }

  Future<void> _setupPc() async {
    await _closePc();
    final config = <String, dynamic>{
      'sdpSemantics': 'unified-plan',
      'iceServers': forceRelay && _relayIce != null
          ? _relayIce
          : [
              {'urls': 'stun:stun.l.google.com:19302'},
              {'urls': 'stun:stun.cloudflare.com:3478'},
            ],
      if (forceRelay) 'iceTransportPolicy': 'relay',
    };
    final pc = await createPeerConnection(config);
    _pc = pc;
    final stream = _localStream;
    if (stream != null) {
      for (final track in stream.getTracks()) {
        await pc.addTrack(track, stream);
      }
    }
    await _attachSendCryptors();
    await _applyUploadLimit();
    pc.onIceCandidate = (candidate) {
      if (candidate.candidate == null || candidate.candidate!.isEmpty) return;
      unawaited(_sendSecret({
        'type': 'ice',
        'candidate': {
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        },
      }));
    };
    pc.onTrack = (event) async {
      if (_pc != pc) return;
      await _attachReceiveCryptor(event);
      await _attachRemoteTrack(event);
      await _applyWindowsAudioDevices();
      _showLive();
    };
    pc.onIceConnectionState = (state) {
      if (_pc != pc) return;
      if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        _showLive();
        unawaited(_applyUploadLimit());
      } else if (state == RTCIceConnectionState.RTCIceConnectionStateChecking ||
          state == RTCIceConnectionState.RTCIceConnectionStateNew) {
        _setStatus(forceRelay ? '正在经中心服接通' : '正在接通', 'wait');
      } else if (state == RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
        _setStatus(forceRelay ? '中心服转发不稳定' : '网络不稳定', 'bad');
      } else if (state == RTCIceConnectionState.RTCIceConnectionStateFailed) {
        _setStatus('连接失败', 'bad');
        canRetry = true;
        _setWait(
          '连接失败',
          forceRelay ? '服务器转发没有成功。请再进入一次。' : '两边无法直连。返回后勾选「强制走中心服」，再进入房间。',
        );
      }
      notifyListeners();
    };
  }

  Future<void> _attachSendCryptors() async {
    final pc = _pc;
    final provider = _keyProvider;
    if (pc == null || provider == null) throw StateError('no-e2ee');
    final senders = await pc.getSenders();
    for (final sender in senders) {
      final track = sender.track;
      if (track == null) continue;
      final id = 'send-${track.kind}-${track.id}';
      if (_cryptors.any((item) => item.participantId == id)) continue;
      final cryptor = await frameCryptorFactory.createFrameCryptorForRtpSender(
        participantId: id,
        sender: sender,
        algorithm: Algorithm.kAesGcm,
        keyProvider: provider,
      );
      await cryptor.setKeyIndex(0);
      await cryptor.setEnabled(true);
      _cryptors.add(cryptor);
    }
  }

  Future<void> _attachReceiveCryptor(RTCTrackEvent event) async {
    final provider = _keyProvider;
    final receiver = event.receiver;
    final track = event.track;
    if (provider == null || receiver == null) return;
    final id = 'recv-${track.kind}-${track.id}';
    if (_cryptors.any((item) => item.participantId == id)) return;
    final cryptor = await frameCryptorFactory.createFrameCryptorForRtpReceiver(
      participantId: id,
      receiver: receiver,
      algorithm: Algorithm.kAesGcm,
      keyProvider: provider,
    );
    await cryptor.setKeyIndex(0);
    await cryptor.setEnabled(true);
    _cryptors.add(cryptor);
  }

  Future<RTCRtpSender?> _sender(String kind) async {
    final pc = _pc;
    if (pc == null) return null;
    for (final sender in await pc.getSenders()) {
      if (sender.track?.kind == kind) return sender;
    }
    return null;
  }

  Future<void> _applyUploadLimit([int attempt = 0]) async {
    final size = resolutionOf(resolutionKey);
    final track = _localStream?.getVideoTracks().firstOrNull;
    if (track != null) {
      try {
        await track.applyConstraints({
          'width': size.width,
          'height': size.height,
          'frameRate': size.fps,
        });
      } catch (_) {}
    }
    final sender = await _sender('video');
    if (sender == null) return;
    final params = sender.parameters;
    final encodings = params.encodings;
    if (encodings == null || encodings.isEmpty) {
      if (attempt < 8) {
        Future<void>.delayed(const Duration(milliseconds: 300), () => _applyUploadLimit(attempt + 1));
      }
      return;
    }
    encodings.first.maxBitrate = size.bitrate;
    encodings.first.maxFramerate = size.fps;
    try {
      await sender.setParameters(params);
    } catch (_) {}
  }

  Future<void> _flushIce() async {
    final pc = _pc;
    if (pc == null) return;
    final queued = List<RTCIceCandidate>.from(_pendingIce);
    _pendingIce.clear();
    for (final candidate in queued) {
      try {
        await pc.addCandidate(candidate);
      } catch (_) {}
    }
  }

  Future<void> _attachRemoteTrack(RTCTrackEvent event) async {
    if (event.streams.isNotEmpty) {
      _remoteStream = event.streams.first;
    } else {
      _remoteStream ??= await createLocalMediaStream('remote');
      final already = _remoteStream!.getTracks().any((track) => track.id == event.track.id);
      if (!already) await _remoteStream!.addTrack(event.track);
    }
    remoteRenderer.srcObject = _remoteStream;
  }

  Future<void> _closePc() async {
    _pendingIce.clear();
    _remoteStream = null;
    if (renderersReady) remoteRenderer.srcObject = null;
    final pc = _pc;
    _pc = null;
    for (final cryptor in _cryptors) {
      try {
        await cryptor.dispose();
      } catch (_) {}
    }
    _cryptors.clear();
    if (pc == null) return;
    pc.onIceCandidate = null;
    pc.onTrack = null;
    pc.onIceConnectionState = null;
    await pc.close();
  }

  void _armKeyTimer() {
    _keyTimer?.cancel();
    _keyTimer = Timer(const Duration(seconds: 8), () {
      if (!_active || _keyReady) return;
      _toast('私钥没有对上，或对方没有响应');
      unawaited(_leaveCall());
    });
  }

  Future<void> _rejectKey() async {
    _send({'type': 'key-mismatch'});
    _toast('两边的私钥不一致');
    await _leaveCall();
  }

  void _showLive() {
    waitTitle = '';
    waitDesc = '';
    canRetry = false;
    _setStatus(peerName.isEmpty ? '已接通' : '已接通 · $peerName', 'live');
    _startDuration();
    notifyListeners();
  }

  void _startDuration() {
    if (_duration != null) return;
    _startedAt = DateTime.now();
    showDuration = true;
    void tick() {
      final total = DateTime.now().difference(_startedAt!).inSeconds;
      final mm = (total ~/ 60).toString().padLeft(2, '0');
      final ss = (total % 60).toString().padLeft(2, '0');
      durationText = '$mm:$ss';
      notifyListeners();
    }

    tick();
    _duration = Timer.periodic(const Duration(seconds: 1), (_) => tick());
  }

  void _stopDuration() {
    _duration?.cancel();
    _duration = null;
    showDuration = false;
    durationText = '00:00';
  }

  void _setWait(String title, String desc) {
    waitTitle = title;
    waitDesc = desc;
    chromeHidden = false;
  }

  void _setStatus(String text, String mode) {
    status = text;
    statusMode = mode;
  }

  void _toast(String text) {
    toast = text;
    notifyListeners();
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(milliseconds: 2600), () {
      toast = null;
      notifyListeners();
    });
  }

  Future<void> _leaveCall() async {
    _active = false;
    _generation += 1;
    _inbox.clear();
    peerName = '';
    forceRelay = false;
    _relayIce = null;
    canRetry = false;
    chromeHidden = false;
    _keyTimer?.cancel();
    _stopDuration();
    await _closePc();
    await _releaseMedia();
    _closeSocket();
    _wipeKey();
    inCall = false;
    waitTitle = '';
    notifyListeners();
  }

  void _closeSocket() {
    _ping?.cancel();
    _ping = null;
    final sub = _socketSub;
    _socketSub = null;
    unawaited(sub?.cancel() ?? Future<void>.value());
    final socket = _socket;
    _socket = null;
    unawaited(socket?.sink.close() ?? Future<void>.value());
  }

  void _wipeKey() {
    _mediaKey = null;
    final raw = _rawKey;
    _rawKey = null;
    if (raw != null) raw.fillRange(0, raw.length, 0);
    final provider = _keyProvider;
    _keyProvider = null;
    if (provider != null) unawaited(provider.dispose());
    _pendingHello = '';
    _keyReady = false;
  }

  String _mediaError(Object err) {
    final text = err.toString();
    if (text.contains('permission')) return '请允许使用摄像头和麦克风';
    if (text.contains('NotAllowed') || text.contains('Permission')) return '请允许使用摄像头和麦克风';
    if (text.contains('NotReadable') || text.contains('TrackStart')) {
      return '摄像头正被其他程序占用';
    }
    return '无法打开摄像头或麦克风';
  }

  bool _looksVirtual(String? label) {
    return RegExp(r'virtual|obs|manycam|snap camera|mmhmm|droidcam|iriun|vcam|nvidia broadcast|虚拟', caseSensitive: false)
        .hasMatch(label ?? '');
  }

  bool _looksFront(String label) {
    if (label.isEmpty) return true;
    return RegExp(r'front|user|前置|facetime|selfie|内置', caseSensitive: false).hasMatch(label);
  }

  String _labelOf(List<MediaDevice> devices, String id) {
    for (final device in devices) {
      if (device.id == id) return device.label;
    }
    return '设备';
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_leaveCall());
    unawaited(localRenderer.dispose());
    unawaited(remoteRenderer.dispose());
    super.dispose();
  }
}
