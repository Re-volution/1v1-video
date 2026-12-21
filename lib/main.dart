import 'package:material_ui/material_ui.dart';

import 'call_page.dart';
import 'lobby_page.dart';
import 'session.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const OneVOneApp());
}

class OneVOneApp extends StatefulWidget {
  const OneVOneApp({super.key});

  @override
  State<OneVOneApp> createState() => _OneVOneAppState();
}

class _OneVOneAppState extends State<OneVOneApp> {
  final CallSession session = CallSession();

  @override
  void initState() {
    super.initState();
    session.addListener(_refresh);
  }

  @override
  void dispose() {
    session.removeListener(_refresh);
    session.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '视频通话',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF101114),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFE8FF47),
          onPrimary: Color(0xFF17180D),
          surface: Color(0xFF16171C),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFFE8FF47),
            foregroundColor: const Color(0xFF17180D),
            minimumSize: const Size.fromHeight(48),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFF1C1D22),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
        ),
      ),
      home: session.inCall
          ? CallPage(session: session)
          : LobbyPage(session: session, onJoined: () {}),
    );
  }
}
