import 'package:flutter/material.dart';
import 'screens/home_screen.dart';
import 'services/room_service.dart';
import 'theme.dart';
import 'widgets/room_state_provider.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize our state management service
  final roomService = RoomService();

  runApp(
    RoomStateProvider(
      service: roomService,
      child: const RoomManagerApp(),
    ),
  );
}

class RoomManagerApp extends StatelessWidget {
  const RoomManagerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Mysic',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      home: const HomeScreen(),
    );
  }
}
