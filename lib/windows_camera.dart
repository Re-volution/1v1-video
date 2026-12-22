import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class WindowsCameraFormat {
  const WindowsCameraFormat(this.width, this.height, this.fps);

  final int width;
  final int height;
  final int fps;
}

class WindowsCamera {
  static const _channel = MethodChannel('onev1/windows_camera');

  static Future<WindowsCameraFormat?> captureFormat({
    required String deviceId,
    required String label,
  }) async {
    if (kIsWeb || !Platform.isWindows) return null;
    try {
      final result = await _channel.invokeMethod<Map<dynamic, dynamic>>('captureFormat', {
        'deviceId': deviceId,
        'label': label,
      });
      if (result == null) return null;
      final width = (result['width'] as num?)?.toInt() ?? 0;
      final height = (result['height'] as num?)?.toInt() ?? 0;
      final fps = (result['fps'] as num?)?.toInt() ?? 0;
      if (width <= 0 || height <= 0) return null;
      return WindowsCameraFormat(width, height, fps > 0 ? fps : 30);
    } catch (_) {
      return null;
    }
  }
}
