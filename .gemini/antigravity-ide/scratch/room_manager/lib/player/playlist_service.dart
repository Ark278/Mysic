// ignore_for_file: avoid_print

/// The room's shared playlist. See docs/PLAYER_PLAN.md section 2.7.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/file_metadata.dart';
import '../services/file_transfer_service.dart';
import '../services/room_manager.dart';
import 'playback_hub.dart';
import 'playback_service.dart';
import 'playback_state.dart';

/// Runs on every device in a room (the host too).
///
/// * The host holds the only editable list. It adds every file that is shared
///   in the room, and sends the whole list to everyone (`PLAYLIST_STATE`)
///   after each change and whenever someone joins or leaves. Other devices
///   replace their copy with it, so all copies are the same.
/// * A song is identified by its content hash, like the player's track, and
///   is in the list at most once. The current song is the player's track.
/// * When a song ends, the host starts the next one through [PlaybackHub], so
///   it starts in sync like any other PLAY.
/// * A device that joins later downloads the songs it is missing: the current
///   one first, then one at a time in playing order. If the person who shared
///   a song has left, the host offers its own copy.
class PlaylistService extends ChangeNotifier {
  /// Creates the service. [hub] is given on the host device only.
  PlaylistService({
    required this.roomManager,
    required this.files,
    required this.playback,
    this.hub,
  }) {
    _removeHandler = roomManager.addMessageHandler(_onMessage);
    _fileSub = files.fileAvailable.listen((_) => _onFileAvailable());
    playback.addListener(_onPlaybackChanged);
    if (hub != null) {
      hub!.onTrackEnded = _onTrackEnded;
      roomManager.addListener(_onRoomChanged);
    }
  }

  /// The room connection.
  final RoomManager roomManager;

  /// Where the songs are downloaded and served.
  final FileTransferService files;

  /// This device's player.
  final PlaybackService playback;

  /// The playback authority, on the host device only.
  final PlaybackHub? hub;

  /// Pressing "previous" later than this into a song restarts it instead.
  static const int restartAfterMs = 3000;

  late final void Function() _removeHandler;
  late final StreamSubscription<String> _fileSub;
  List<FileMetadata> _items = const [];

  /// Transfers this device has already been told about, so a download the
  /// user cancelled is not started again by the next update.
  final Set<String> _seen = {};

  /// Songs to download, by content hash (see [_fetchNext]).
  final Map<String, FileMetadata> _toFetch = {};
  bool _fetching = false;

  /// Songs the host is about to offer because their sharer left.
  final Set<String> _adopting = {};
  bool _disposed = false;

  /// The songs in playing order.
  List<FileMetadata> get items => _items;

  /// Whether this device may change the playlist.
  bool get canControl => hub != null;

  /// Content hash of the current song, if any.
  String? get currentHash => (hub?.state ?? playback.state).trackHash;

  /// Position of the current song in [items], or -1.
  int get currentIndex => _indexOf(currentHash);

  /// Whether a song follows the current one.
  bool get hasNext => _items.isNotEmpty && currentIndex + 1 < _items.length;

  /// Whether [song] is on this device, ready to play.
  bool isOnThisPhone(FileMetadata song) => files.hasFile(song.sha256Hash);

  int _indexOf(String? hash) =>
      _items.indexWhere((m) => m.sha256Hash == hash);

  // ------------------------------------------------------------ host: change

  /// Adds [song] at the end. A song that is already in the list stays where it
  /// is and is downloaded from its newest source from now on.
  void add(FileMetadata song) {
    if (hub == null || _disposed) return;
    final i = _indexOf(song.sha256Hash);
    if (i < 0) {
      _update([..._items, song]);
    } else if (_items[i].senderUserId != roomManager.userId ||
        song.senderUserId == roomManager.userId) {
      _update([..._items]..[i] = song);
    }
  }

  /// Takes the song [hash] out. If it is the current one, the song after it
  /// takes its place, playing if the room was.
  void remove(String hash) {
    final h = hub;
    final i = _indexOf(hash);
    if (h == null || i < 0) return;
    final wasCurrent = currentHash == hash;
    final playing = h.wantsPlaying;
    _update([..._items]..removeAt(i));
    if (!wasCurrent) return;
    if (i < _items.length) {
      _select(i, play: playing);
    } else {
      h.unload(roomManager.userId);
    }
  }

  /// Moves the song [hash] to position [index] of the resulting list.
  void move(String hash, int index) {
    final from = _indexOf(hash);
    if (hub == null || from < 0) return;
    final next = [..._items];
    final song = next.removeAt(from);
    final to = index.clamp(0, next.length);
    if (to == from) return;
    _update(next..insert(to, song));
  }

  /// Moves the song [hash] to right after the current one.
  void playNext(String hash) {
    final from = _indexOf(hash);
    final current = currentIndex;
    if (from < 0 || from == current) return;
    move(hash, from < current ? current : current + 1);
  }

  // -------------------------------------------------------------- host: play

  /// Plays the song [hash] from the start on every device.
  void play(String hash) {
    final i = _indexOf(hash);
    if (i >= 0) _select(i, play: true);
  }

  /// Skips to the next song, if there is one.
  void next() {
    if (hasNext) _select(currentIndex + 1, play: true);
  }

  /// Goes back to the start of the song or, near its start, to the song before.
  void previous() {
    final h = hub;
    if (h == null) return;
    final i = currentIndex;
    if (i > 0 && h.state.positionAt(h.nowMs()) <= restartAfterMs) {
      _select(i - 1, play: true);
    } else {
      h.seek(roomManager.userId, 0);
    }
  }

  void _select(int index, {required bool play}) {
    final h = hub;
    if (h == null) return;
    final song = _items[index];
    h.load(roomManager.userId, song.sha256Hash, fileName: song.fileName);
    if (play) h.play(roomManager.userId, positionMs: 0);
  }

  bool _onTrackEnded() {
    if (_disposed || !hasNext) return false;
    next();
    return true;
  }

  // ----------------------------------------------------------- host: sharing

  void _update(List<FileMetadata> next) {
    _apply(next);
    _broadcast();
  }

  void _broadcast() {
    roomManager.sendToAll({
      'type': PlayerMessages.playlist,
      'payload': {'items': _items.map((m) => m.toJson()).toList()},
    });
  }

  void _onRoomChanged() {
    if (_disposed || _items.isEmpty) return;
    _broadcast(); // someone may have joined
    _adoptOrphans();
  }

  /// Offers the host's copy of songs whose sharer is gone, so that people who
  /// join later can still get them.
  void _adoptOrphans() {
    if (hub == null || !roomManager.isHost) return;
    for (final song in _items) {
      final hash = song.sha256Hash;
      if (roomManager.hasUserId(song.senderUserId) ||
          !files.hasFile(hash) ||
          !_adopting.add(hash)) {
        continue;
      }
      unawaited(_adopt(song).whenComplete(() => _adopting.remove(hash)));
    }
  }

  Future<void> _adopt(FileMetadata song) async {
    try {
      final offer = await files.reshare(
        song,
        senderUserId: roomManager.userId,
        senderName: roomManager.userName,
        senderIp: roomManager.hostAddress,
      );
      if (offer == null) return;
      final i = _items.indexOf(song);
      if (_disposed || i < 0) {
        await files.stopShare(offer.transferId); // removed meanwhile
        return;
      }
      _update([..._items]..[i] = offer);
    } catch (e) {
      print('[PLAYLIST] Could not offer ${song.fileName}: $e');
    }
  }

  // ------------------------------------------------------------- all devices

  void _onMessage(Map<String, dynamic> message) {
    if (_disposed) return;
    final payload = message['payload'];
    if (payload is! Map<String, dynamic>) return;
    switch (message['type']) {
      case 'FILE_METADATA':
        // FileTransferService downloads it.
        final song = FileMetadata.fromJson(payload);
        _seen.add(song.transferId);
        add(song);
      case PlayerMessages.playlist:
        if (hub != null) return;
        final items = payload['items'];
        if (items is! List) return;
        final songs = [
          for (final m in items)
            FileMetadata.fromJson((m as Map).cast<String, dynamic>()),
        ];
        _apply(songs);
        for (final song in songs) {
          if (_seen.add(song.transferId)) _toFetch[song.sha256Hash] = song;
        }
        unawaited(_fetchNext());
    }
  }

  /// Replaces the list and winds down transfers of songs that were taken out.
  void _apply(List<FileMetadata> next) {
    final kept = {for (final m in next) m.sha256Hash};
    for (final m in _items) {
      final hash = m.sha256Hash;
      if (kept.contains(hash)) continue;
      _toFetch.remove(hash);
      for (final share in files.activeShares) {
        if (share.sha256Hash == hash) {
          unawaited(files.stopShare(share.transferId));
        }
      }
      for (final id in files.activeDownloadIds) {
        if (files.receivedMetadata(id)?.sha256Hash == hash) {
          unawaited(files.cancelDownload(id));
        }
      }
    }
    _items = List.unmodifiable(next);
    notifyListeners();
  }

  /// Downloads the songs in [_toFetch] one after another, so that the ones
  /// needed first are not slowed down by the rest.
  Future<void> _fetchNext() async {
    if (_fetching) return;
    _fetching = true;
    try {
      while (_toFetch.isNotEmpty && !_disposed) {
        final song = _toFetch.remove(_nextToFetch());
        if (song != null) await files.fetch(song);
      }
    } catch (e) {
      print('[PLAYLIST] Download failed: $e');
    } finally {
      _fetching = false;
    }
  }

  /// The missing song that is played soonest: from the current one to the end
  /// of the list, then the ones before it.
  String _nextToFetch() {
    final start = currentIndex < 0 ? 0 : currentIndex;
    for (final m in [..._items.skip(start), ..._items.take(start)]) {
      if (_toFetch.containsKey(m.sha256Hash)) return m.sha256Hash;
    }
    return _toFetch.keys.first;
  }

  void _onPlaybackChanged() {
    if (_disposed) return;
    // The song that is on now does not wait for its turn.
    final song = _toFetch.remove(currentHash);
    if (song != null) {
      unawaited(files.fetch(song).catchError((Object e) {
        print('[PLAYLIST] Download failed: $e');
      }));
    }
    notifyListeners();
  }

  void _onFileAvailable() {
    if (_disposed) return;
    notifyListeners();
    _adoptOrphans();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _removeHandler();
    unawaited(_fileSub.cancel());
    playback.removeListener(_onPlaybackChanged);
    if (hub != null) {
      hub!.onTrackEnded = null;
      roomManager.removeListener(_onRoomChanged);
    }
    super.dispose();
  }
}
