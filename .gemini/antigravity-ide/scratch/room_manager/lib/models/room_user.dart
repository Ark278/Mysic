class RoomUser {
  final String id;
  final String name;
  final bool isHost;
  final String deviceId;

  const RoomUser({
    required this.id,
    required this.name,
    this.isHost = false,
    this.deviceId = '',
  });
}
