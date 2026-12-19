import 'package:flutter/material.dart';
import 'services/room_service.dart';
import 'widgets/room_state_provider.dart';
import 'screens/home_screen.dart';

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
    // Elegant Material 3 color seeds
    const seedColor = Colors.indigo;

    return MaterialApp(
      title: 'Room Manager',
      debugShowCheckedModeBanner: false,
      
      // Light Mode Material 3 Theme Configuration
      themeMode: ThemeMode.system,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seedColor,
          brightness: Brightness.light,
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
        ),
        appBarTheme: const AppBarTheme(
          centerTitle: true,
          titleTextStyle: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: Colors.black87,
          ),
        ),
      ),
      
      // Dark Mode Material 3 Theme Configuration
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seedColor,
          brightness: Brightness.dark,
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
        ),
        appBarTheme: const AppBarTheme(
          centerTitle: true,
          titleTextStyle: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
      ),
      
      home: const HomeScreen(),
    );
  }
}
