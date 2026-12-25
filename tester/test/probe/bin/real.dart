// Runs the checks on real dart:io: dart tester/test/probe/bin/real.dart
import 'dart:io';

import '../lib/checks.dart' as checks;

Future<void> main() async => exit(await checks.main());
