import '../models/room_user.dart';

/// How the member [user] is listed on the device of the member [myId].
///
/// The app has no names yet: every guest calls itself "You" and every host
/// "Host". Shown as they are, a phone would list other people as "You", so
/// those names are replaced by the member's role here.
String memberLabel(RoomUser user, List<RoomUser> users, String? myId) {
  final isMe = user.id == myId;
  final unnamed = user.name.isEmpty || user.name == 'You' || user.name == 'Host';
  if (!unnamed) return isMe ? '${user.name} (you)' : user.name;
  if (isMe) return 'You';
  if (user.isHost) return 'Host';
  final guests = users.where((u) => !u.isHost).toList();
  return 'Guest ${guests.indexWhere((u) => u.id == user.id) + 1}';
}

/// [fileName] without its .mp3 ending, for use as a song title.
String songTitle(String fileName) {
  final title =
      fileName.replaceFirst(RegExp(r'\.mp3$', caseSensitive: false), '').trim();
  return title.isEmpty ? fileName : title;
}
