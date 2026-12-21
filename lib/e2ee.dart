import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

final _random = Random.secure();

Uint8List randomBytes(int length) {
  final bytes = Uint8List(length);
  for (var i = 0; i < length; i++) {
    bytes[i] = _random.nextInt(256);
  }
  return bytes;
}

String newNonce() {
  return base64UrlEncode(randomBytes(16));
}

/// 和网页同一套：PBKDF2-SHA256，100000 次，盐为 `1v1-video-e2ee-v1|房间号`。
Future<SecretKey> deriveCallKey(String secret, String room) {
  final pbkdf2 = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: 100000,
    bits: 256,
  );
  return pbkdf2.deriveKey(
    secretKey: SecretKey(utf8.encode(secret)),
    nonce: utf8.encode('1v1-video-e2ee-v1|$room'),
  );
}

Future<Uint8List> exportKeyBytes(SecretKey key) async {
  return Uint8List.fromList(await key.extractBytes());
}

/// 网页信令格式：12 字节 IV + AES-GCM 密文和 16 字节校验。
Future<String> encryptJson(SecretKey key, Map<String, Object?> value) async {
  final iv = randomBytes(12);
  final box = await AesGcm.with256bits().encrypt(
    utf8.encode(jsonEncode(value)),
    secretKey: key,
    nonce: iv,
  );
  final packed = Uint8List(iv.length + box.cipherText.length + box.mac.bytes.length);
  packed.setAll(0, iv);
  packed.setAll(iv.length, box.cipherText);
  packed.setAll(iv.length + box.cipherText.length, box.mac.bytes);
  return base64Encode(packed);
}

Future<Map<String, dynamic>> decryptJson(SecretKey key, String payload) async {
  final packed = base64Decode(payload);
  if (packed.length < 12 + 16) {
    throw const FormatException('short');
  }
  final plain = await AesGcm.with256bits().decrypt(
    SecretBox(
      packed.sublist(12, packed.length - 16),
      nonce: packed.sublist(0, 12),
      mac: Mac(packed.sublist(packed.length - 16)),
    ),
    secretKey: key,
  );
  final decoded = jsonDecode(utf8.decode(plain));
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('payload');
  }
  return decoded;
}
