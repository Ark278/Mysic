import 'package:flutter/material.dart';

import 'checks.dart' as checks;

void main() {
  runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('Results are in the app log.')))));
  checks.main();
}
