import 'package:room_manager/models/discovered_room.dart';
import 'package:room_manager/services/lan_scanner.dart';

/// A scanner that finds [rooms] without touching the network.
class FakeLanScanner extends LanScanner {
  List<DiscoveredRoom> rooms = [];
  int scans = 0;

  @override
  Future<List<DiscoveredRoom>> scan() async {
    scans++;
    return List.of(rooms);
  }
}
