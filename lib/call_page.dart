import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'session.dart';

class CallPage extends StatefulWidget {
  const CallPage({super.key, required this.session});

  final CallSession session;

  @override
  State<CallPage> createState() => _CallPageState();
}

class _CallPageState extends State<CallPage> {
  Offset? _pip;
  String _shape = 'square';
  bool _holding = false;
  bool _menu = false;
  Timer? _hold;
  Offset? _dragStart;
  Offset? _pipStart;
  bool _dragged = false;

  CallSession get session => widget.session;

  @override
  void initState() {
    super.initState();
    session.addListener(_onSession);
    _restorePip();
  }

  @override
  void dispose() {
    _hold?.cancel();
    session.removeListener(_onSession);
    super.dispose();
  }

  void _onSession() {
    if (mounted) setState(() {});
  }

  Future<void> _restorePip() async {
    final prefs = await SharedPreferences.getInstance();
    final x = prefs.getDouble('vc-pip-x');
    final y = prefs.getDouble('vc-pip-y');
    if (!mounted || x == null || y == null) return;
    setState(() => _pip = Offset(x, y));
  }

  Future<void> _rememberPip(Size bounds, Offset pixel) async {
    if (bounds.width <= 0 || bounds.height <= 0) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('vc-pip-x', pixel.dx / bounds.width);
    await prefs.setDouble('vc-pip-y', pixel.dy / bounds.height);
  }

  Size _pipSize(bool wideScreen) {
    final base = wideScreen ? 200.0 : 108.0;
    switch (_shape) {
      case 'tall':
        return Size(base, base * 4 / 3);
      case 'wide':
        final width = wideScreen ? 280.0 : 160.0;
        return Size(width, width * 3 / 4);
      default:
        return Size(base, base);
    }
  }

  Offset _clamp(Offset pixel, Size bounds, Size pip) {
    const margin = 8.0;
    final maxX = (bounds.width - pip.width - margin).clamp(margin, bounds.width);
    final maxY = (bounds.height - pip.height - margin).clamp(margin, bounds.height);
    return Offset(pixel.dx.clamp(margin, maxX), pixel.dy.clamp(margin, maxY));
  }

  void _cancelHold() {
    _hold?.cancel();
    _hold = null;
    if (_holding) setState(() => _holding = false);
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 800;
    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final bounds = Size(constraints.maxWidth, constraints.maxHeight);
          final pip = _pipSize(wide);
          final saved = _pip;
          final pixel = _clamp(
            saved == null
                ? Offset(bounds.width - pip.width - 14, bounds.height - pip.height - 112)
                : Offset(saved.dx * bounds.width, saved.dy * bounds.height),
            bounds,
            pip,
          );
          final hide = session.chromeHidden;
          return GestureDetector(
            onTap: () {
              if (_menu) {
                setState(() => _menu = false);
                return;
              }
              session.toggleChrome();
            },
            child: Stack(
              children: [
                Positioned.fill(
                  child: RTCVideoView(
                    session.remoteRenderer,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  ),
                ),
                if (session.waitTitle.isNotEmpty) _waiting(),
                if (!hide) _topBar(),
                if (!hide) _pickers(),
                Positioned(
                  left: pixel.dx,
                  top: pixel.dy,
                  child: _localPip(pip, bounds, pixel),
                ),
                if (_menu) _shapeMenu(pixel, pip, bounds),
                if (!hide) _controls(),
                if (session.toast != null) _toast(session.toast!),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _waiting() {
    return Positioned.fill(
      child: ColoredBox(
        color: const Color(0xCC101114),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(session.waitTitle, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Text(session.waitDesc, style: const TextStyle(color: Color(0xFF9A958C))),
              const SizedBox(height: 8),
              Text('房间 ${session.roomId}', style: const TextStyle(color: Color(0xFFE8FF47))),
              if (session.canRetry) ...[
                const SizedBox(height: 16),
                OutlinedButton(onPressed: session.retry, child: const Text('重新连接')),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _topBar() {
    final color = switch (session.statusMode) {
      'live' => const Color(0xFFE8FF47),
      'bad' => const Color(0xFFFF4D42),
      _ => const Color(0xFF9A958C),
    };
    return Positioned(
      left: 16,
      right: 16,
      top: MediaQuery.paddingOf(context).top + 12,
      child: Row(
        children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 8),
          Text(session.status),
          if (session.showDuration) ...[
            const SizedBox(width: 8),
            Text(session.durationText, style: const TextStyle(color: Color(0xFF9A958C))),
          ],
          const Spacer(),
          Text('${session.roomId} · 加密'),
        ],
      ),
    );
  }

  Widget _pickers() {
    return Positioned(
      left: 12,
      right: 12,
      top: MediaQuery.paddingOf(context).top + 48,
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _drop(
            '分辨率',
            session.resolutionKey,
            [for (final item in resolutions) DropdownMenuItem(value: item.key, child: Text(item.label))],
            session.setResolution,
          ),
          if (session.cameras.length > 1)
            _drop(
              '摄像头',
              session.cameras.any((item) => item.id == session.cameraId) ? session.cameraId : session.cameras.first.id,
              [for (final item in session.cameras) DropdownMenuItem(value: item.id, child: Text(item.label))],
              session.useCamera,
            ),
          if (session.mics.length > 1)
            _drop(
              '麦克风',
              session.mics.any((item) => item.id == session.micId) ? session.micId : session.mics.first.id,
              [for (final item in session.mics) DropdownMenuItem(value: item.id, child: Text(item.label))],
              session.useMic,
            ),
        ],
      ),
    );
  }

  Widget _drop(String label, String value, List<DropdownMenuItem<String>> items, Future<void> Function(String) onChanged) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(color: const Color(0xCC16171C), borderRadius: BorderRadius.circular(12)),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          items: items,
          onChanged: (next) {
            if (next != null) onChanged(next);
          },
        ),
      ),
    );
  }

  Widget _localPip(Size pip, Size bounds, Offset pixel) {
    return Listener(
      onPointerDown: (event) {
        _dragStart = event.position;
        _pipStart = pixel;
        _dragged = false;
        _hold?.cancel();
        setState(() => _holding = true);
        _hold = Timer(const Duration(seconds: 3), () {
          if (!mounted || _dragged) return;
          setState(() {
            _holding = false;
            _menu = true;
          });
        });
      },
      onPointerMove: (event) {
        final start = _dragStart;
        final origin = _pipStart;
        if (start == null || origin == null) return;
        if ((event.position - start).distance > 4) {
          _dragged = true;
          _cancelHold();
          final next = _clamp(origin + (event.position - start), bounds, pip);
          setState(() => _pip = Offset(next.dx / bounds.width, next.dy / bounds.height));
        }
      },
      onPointerUp: (_) {
        _cancelHold();
        if (_dragged && _pip != null) {
          _rememberPip(bounds, Offset(_pip!.dx * bounds.width, _pip!.dy * bounds.height));
        }
        _dragStart = null;
      },
      onPointerCancel: (_) => _cancelHold(),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        width: pip.width,
        height: pip.height,
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _holding ? const Color(0xFFE8FF47) : const Color(0x33FFFFFF), width: _holding ? 3 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            RTCVideoView(
              session.localRenderer,
              mirror: session.mirrorLocal,
              objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
            ),
            if (!session.camOn || session.localRenderer.srcObject?.getVideoTracks().isEmpty == true)
              const ColoredBox(
                color: Color(0xCC101114),
                child: Center(child: Text('摄像头已关')),
              ),
            if (session.cameras.length > 1)
              Positioned(
                right: 4,
                bottom: 4,
                child: IconButton.filled(
                  style: IconButton.styleFrom(backgroundColor: const Color(0xCC101114), foregroundColor: Colors.white),
                  onPressed: session.flipCamera,
                  icon: const Icon(Icons.cameraswitch, size: 18),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _shapeMenu(Offset pixel, Size pip, Size bounds) {
    final top = pixel.dy > 140 ? pixel.dy - 132 : pixel.dy + pip.height + 8;
    final left = pixel.dx.clamp(8.0, bounds.width - 128);
    return Positioned(
      left: left,
      top: top,
      child: Material(
        color: const Color(0xE6101114),
        borderRadius: BorderRadius.circular(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final item in const [('square', '正方形'), ('tall', '竖长'), ('wide', '横长')])
              TextButton(
                onPressed: () => setState(() {
                  _shape = item.$1;
                  _menu = false;
                }),
                child: Text(item.$2, style: TextStyle(color: _shape == item.$1 ? const Color(0xFFE8FF47) : Colors.white)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _controls() {
    return Positioned(
      left: 0,
      right: 0,
      bottom: MediaQuery.paddingOf(context).bottom + 18,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _round(session.micOn ? Icons.mic : Icons.mic_off, session.toggleMic, session.micOn),
          const SizedBox(width: 18),
          _round(Icons.call_end, session.hangUp, false, danger: true),
          const SizedBox(width: 18),
          _round(session.camOn ? Icons.videocam : Icons.videocam_off, session.toggleCam, session.camOn),
        ],
      ),
    );
  }

  Widget _round(IconData icon, VoidCallback onPressed, bool on, {bool danger = false}) {
    return IconButton.filled(
      style: IconButton.styleFrom(
        backgroundColor: danger ? const Color(0xFFFF4D42) : (on ? const Color(0xFF2A2C33) : const Color(0xFF3A3D46)),
        foregroundColor: Colors.white,
        minimumSize: const Size(58, 58),
      ),
      onPressed: onPressed,
      icon: Icon(icon),
    );
  }

  Widget _toast(String text) {
    return Positioned(
      left: 24,
      right: 24,
      bottom: 110,
      child: IgnorePointer(
        child: Center(
          child: DecoratedBox(
            decoration: BoxDecoration(color: const Color(0xE616171C), borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Text(text),
            ),
          ),
        ),
      ),
    );
  }
}
