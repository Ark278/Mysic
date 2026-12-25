import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

/// The IOSink behaviour shared by files, sockets and HTTP bodies: writes are
/// queued in order, errors surface on [flush], [close] and [done].
mixin SinkBase implements io.IOSink {
  Future<void> sinkWrite(Uint8List data);
  Future<void> sinkClose();

  Future<void> _tail = Future.value();
  final Completer<void> _finished = Completer();
  Object? _error;
  bool _closing = false;
  bool _adding = false;

  Future<void> _enqueue(Future<void> Function() step) {
    final run = _tail.then((_) async {
      if (_error != null) return;
      try {
        await step();
      } catch (e, s) {
        sinkFail(e, s);
      }
    });
    return _tail = run;
  }

  void sinkFail(Object e, [StackTrace? s]) {
    _error ??= e;
    if (!_finished.isCompleted) {
      _finished.future.ignore();
      _finished.completeError(e, s);
    }
  }

  /// Completes [done]; further writes are still accepted and dropped.
  void sinkDone() {
    if (!_finished.isCompleted) _finished.complete();
  }

  /// Marks the sink finished without waiting for queued data.
  void sinkFinish() {
    _closing = true;
    if (!_finished.isCompleted) _finished.complete();
  }

  void _check() {
    if (_closing) throw StateError('StreamSink is closed');
    if (_adding) throw StateError('StreamSink is bound to a stream');
  }

  @override
  Encoding encoding = utf8;

  @override
  void add(List<int> data) {
    _check();
    final copy = Uint8List.fromList(data);
    _enqueue(() => sinkWrite(copy));
  }

  @override
  void write(Object? object) => add(encoding.encode('$object'));

  @override
  void writeln([Object? object = '']) => write('$object\n');

  @override
  void writeAll(Iterable objects, [String separator = '']) => write(objects.join(separator));

  @override
  void writeCharCode(int charCode) => write(String.fromCharCode(charCode));

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    _check();
    sinkFail(error, stackTrace);
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    _check();
    _adding = true;
    try {
      await for (final data in stream) {
        if (_error != null) break;
        await _enqueue(() => sinkWrite(Uint8List.fromList(data)));
      }
    } catch (e, s) {
      sinkFail(e, s);
    } finally {
      _adding = false;
    }
    if (_error != null) throw _error!;
  }

  @override
  Future<void> flush() async {
    await _tail;
    if (_error != null) throw _error!;
  }

  @override
  Future close() {
    if (!_closing) {
      _closing = true;
      _enqueue(sinkClose).then((_) {
        if (!_finished.isCompleted) _finished.complete();
      });
    }
    return _finished.future;
  }

  @override
  Future get done => _finished.future;
}

/// For members of dart:io that nothing here simulates yet.
Never notSimulated(String what) =>
    throw UnsupportedError('$what is not available in the browser tester. Test it on a real phone.');
