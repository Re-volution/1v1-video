/// 没写端口时按 7879。没写协议时按 https。
Uri? parseServer(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return null;
  if (!text.contains('://')) text = 'https://$text';
  final uri = Uri.tryParse(text);
  if (uri == null || uri.host.isEmpty) return null;
  if (uri.scheme != 'https' && uri.scheme != 'http') return null;
  final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 7879 : 80);
  return Uri(scheme: uri.scheme, host: uri.host, port: port);
}

Uri signalingUri(Uri server) {
  return Uri(
    scheme: server.scheme == 'https' ? 'wss' : 'ws',
    host: server.host,
    port: server.port,
    path: '/ws',
  );
}

String normalizeRoom(String raw) {
  final text = raw.trim();
  final uri = Uri.tryParse(text);
  if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
    final room = uri.queryParameters['room'];
    if (room != null && room.trim().isNotEmpty) {
      return room.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');
    }
  }
  return text.toLowerCase().replaceAll(RegExp(r'\s+'), '');
}

bool validRoom(String room) => RegExp(r'^[a-z0-9]{3,12}$').hasMatch(room);
