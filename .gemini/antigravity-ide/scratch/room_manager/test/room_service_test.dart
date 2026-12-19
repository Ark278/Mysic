import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:room_manager/services/room_service.dart';

void main() {
  group('RoomService Tests', () {
    late RoomService roomService;

    setUp(() {
      roomService = RoomService();
    });

    test('should generate a unique 6-character room code', () {
      final code = roomService.createRoom();
      expect(code, isNotNull);
      expect(code.length, equals(6));
      // Code should match uppercase alphanumeric format
      expect(RegExp(r'^[A-Z0-9]{6}$').hasMatch(code), isTrue);
    });

    test('should register a newly created room', () {
      final code = roomService.createRoom();
      expect(roomService.activeRooms.containsKey(code), isTrue);
    });

    test('should allow joining an existing room', () {
      final code = roomService.createRoom();
      final success = roomService.joinRoom(code);
      expect(success, isTrue);
      expect(roomService.currentRoom, isNotNull);
      expect(roomService.currentRoom!.code, equals(code));
    });

    test('should not allow joining a non-existent room', () {
      final success = roomService.joinRoom('BADCOD');
      expect(success, isFalse);
      expect(roomService.currentRoom, isNull);
    });

    test('should clear current room on leaving', () {
      final code = roomService.createRoom();
      roomService.joinRoom(code);
      expect(roomService.currentRoom, isNotNull);

      roomService.leaveCurrentRoom();
      expect(roomService.currentRoom, isNull);
    });
  });

  group('RoomManager & Security Tests', () {
    late RoomService roomService;
    late Directory _tmpDir;

    setUp(() {
      roomService = RoomService();
      _tmpDir = Directory.systemTemp.createTempSync('room_manager_test_');
    });

    tearDown(() {
      _tmpDir.deleteSync(recursive: true);
    });

    File _createTempFile(String relativePath) {
      final file = File('${_tmpDir.path}/$relativePath');
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync([0, 1, 2, 3, 4]);
      return file;
    }

    test('should prevent path traversal when sharing and sanitizing filename', () async {
      final ft = roomService.fileTransferService;
      final file = _createTempFile('unsafe../../filename.mp3');
      final fileMetadata = await ft.shareFile(
        file: file,
        senderUserId: 'user1',
        senderName: 'User 1',
      );

      // Verify the filename field was sanitized or resolved to basename correctly
      expect(fileMetadata.fileName, equals('filename.mp3'));
      await ft.stopSharing();
    });

    test('should generate a secure download token when sharing a file', () async {
      final ft = roomService.fileTransferService;
      final file = _createTempFile('filename.mp3');
      final fileMetadata = await ft.shareFile(
        file: file,
        senderUserId: 'user1',
        senderName: 'User 1',
      );

      expect(fileMetadata.authToken, isNotNull);
      expect(fileMetadata.authToken!.length, greaterThan(10));
      await ft.stopSharing();
    });
  });
}
