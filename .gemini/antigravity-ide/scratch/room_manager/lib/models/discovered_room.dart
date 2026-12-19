class DiscoveredRoom {
  final String name;
  final String hostIp;
  final int port;
  final int memberCount;
  final String roomCode;

  const DiscoveredRoom({
    required this.name,
    required this.hostIp,
    required this.port,
    this.memberCount = 0,
    required this.roomCode,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DiscoveredRoom &&
        other.name == name &&
        other.hostIp == hostIp &&
        other.port == port;
  }

  @override
  int get hashCode => Object.hash(name, hostIp, port);
}
