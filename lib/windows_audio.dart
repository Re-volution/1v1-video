import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class WindowsAudio {
  static const _channel = MethodChannel('onev1/windows_audio');

  static Future<String> defaultInput() => _endpoint('defaultInput');

  static Future<String> defaultOutput() => _endpoint('defaultOutput');

  static Future<String> _endpoint(String method) async {
    if (kIsWeb || !Platform.isWindows) return '';
    try {
      return await _channel.invokeMethod<String>(method) ?? '';
    } catch (_) {
      return '';
    }
  }
}
