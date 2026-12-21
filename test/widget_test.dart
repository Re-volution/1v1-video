import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onev1desk/e2ee.dart';
import 'package:onev1desk/main.dart';
import 'package:onev1desk/server_url.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('room and server parsing', () {
    expect(normalizeRoom(' https://call.example:7879/?room=Ab12 '), 'ab12');
    expect(validRoom('ab12'), isTrue);
    expect(parseServer('call.example')!.port, 7879);
    expect(signalingUri(parseServer('https://call.example:7879')!).toString(), 'wss://call.example:7879/ws');
  });

  test('signaling encryption roundtrip', () async {
    final key = await deriveCallKey('same-secret', 'room1');
    final other = await deriveCallKey('other-secret', 'room1');
    final packed = await encryptJson(key, {'type': 'hello', 'nonce': 'abc'});
    final opened = await decryptJson(key, packed);
    expect(opened['type'], 'hello');
    expect(opened['nonce'], 'abc');
    await expectLater(decryptJson(other, packed), throwsA(anything));
  });

  testWidgets('lobby asks for the server, room, and key', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const OneVOneApp());
    await tester.pumpAndSettle();
    expect(find.text('视频通话'), findsOneWidget);
    expect(find.text('进入房间'), findsOneWidget);
    expect(find.text('服务器'), findsOneWidget);
  });
}
