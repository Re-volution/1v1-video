import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'server_url.dart';
import 'session.dart';

class LobbyPage extends StatefulWidget {
  const LobbyPage({super.key, required this.session, required this.onJoined});

  final CallSession session;
  final VoidCallback onJoined;

  @override
  State<LobbyPage> createState() => _LobbyPageState();
}

class _LobbyPageState extends State<LobbyPage> {
  final _server = TextEditingController();
  final _room = TextEditingController();
  final _secret = TextEditingController();
  final _name = TextEditingController();
  String _resolution = '720';
  bool _relay = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _server.text = prefs.getString('vc-server') ?? '';
      _name.text = prefs.getString('vc-name') ?? '';
      _resolution = prefs.getString('vc-size') ?? '720';
      final mic = prefs.getString('vc-mic');
      if (mic != null) widget.session.micId = mic;
    });
  }

  @override
  void dispose() {
    _server.dispose();
    _room.dispose();
    _secret.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _join() async {
    final server = parseServer(_server.text);
    final room = normalizeRoom(_room.text);
    final secret = _secret.text;
    if (server == null) {
      setState(() => _error = '请填写服务器地址，例如 https://地址:7879');
      return;
    }
    if (!validRoom(room)) {
      setState(() => _error = '房间号需要 3 到 12 位字母或数字');
      return;
    }
    if (secret.trim().length < 4 || secret.length > 128) {
      setState(() => _error = '私钥至少 4 位，两边要完全一致');
      return;
    }
    setState(() => _error = null);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('vc-server', _server.text.trim());
    await prefs.setString('vc-size', _resolution);
    final name = _name.text.trim();
    if (name.isEmpty) {
      await prefs.remove('vc-name');
    } else {
      await prefs.setString('vc-name', name);
    }
    final failure = await widget.session.join(
      server: server,
      room: room,
      secret: secret,
      name: name,
      relay: _relay,
      resolution: _resolution,
    );
    if (!mounted) return;
    if (failure != null) {
      setState(() => _error = failure);
      return;
    }
    _secret.clear();
    widget.onJoined();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(-0.8, -1),
            radius: 1.2,
            colors: [Color(0x29E8FF47), Color(0xFF101114)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
                shrinkWrap: true,
                children: [
                  const Text('视频通话', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  const Text('同一个房间、同一串私钥，最多两个人', style: TextStyle(color: Color(0xFF9A958C))),
                  const SizedBox(height: 22),
                  _field('服务器', _server, hint: 'https://地址:7879'),
                  Row(
                    children: [
                      const Expanded(child: Text('房间号')),
                      TextButton(
                        onPressed: () {
                          _room.text = '${1000 + DateTime.now().millisecond % 9000}';
                        },
                        child: const Text('随机一个'),
                      ),
                    ],
                  ),
                  TextField(
                    controller: _room,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(hintText: '例如 1024'),
                  ),
                  const SizedBox(height: 12),
                  _field('私钥', _secret, hint: '两边输入同一串私钥', obscure: true),
                  _field('你的名字', _name, hint: '对方会看到这个名字'),
                  const Text('上传分辨率'),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<String>(
                    initialValue: _resolution,
                    items: [
                      for (final item in resolutions)
                        DropdownMenuItem(value: item.key, child: Text(item.label)),
                    ],
                    onChanged: (value) {
                      if (value != null) setState(() => _resolution = value);
                    },
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _relay,
                    onChanged: (value) => setState(() => _relay = value ?? false),
                    title: const Text('强制走中心服，由服务器转发音视频'),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(_error!, style: const TextStyle(color: Color(0xFFFF4D42))),
                    ),
                  FilledButton(
                    onPressed: widget.session.joining ? null : _join,
                    child: Text(widget.session.joining ? '正在打开摄像头…' : '进入房间'),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    '私钥只留在这台设备上，不会发给服务器。网页、电脑版和安卓版可以互通。直连失败时勾选中心服。',
                    style: TextStyle(color: Color(0xFF6F6A62), height: 1.4),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _field(String label, TextEditingController controller, {required String hint, bool obscure = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label),
          const SizedBox(height: 6),
          TextField(
            controller: controller,
            obscureText: obscure,
            decoration: InputDecoration(hintText: hint),
          ),
        ],
      ),
    );
  }
}
