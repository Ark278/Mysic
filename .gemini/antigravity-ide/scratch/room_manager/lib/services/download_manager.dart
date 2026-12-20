import 'package:flutter/foundation.dart';

enum DownloadStatus { pending, downloading, completed, failed, cancelled }

class DownloadTask {
  final String fileId;
  final String fileName;
  final int totalBytes;
  int receivedBytes;
  DownloadStatus status;
  String? error;
  DateTime? startTime;
  Duration? elapsed;

  DownloadTask({
    required this.fileId,
    required this.fileName,
    required this.totalBytes,
    this.receivedBytes = 0,
    this.status = DownloadStatus.pending,
    this.error,
    this.startTime,
    this.elapsed,
  });

  double get progress => totalBytes > 0 ? receivedBytes / totalBytes : 0.0;
}

class TransferResult {
  final String receiverUserId;
  final String receiverName;
  final String fileId;
  final bool success;
  final bool alreadyHas;
  final String? error;

  const TransferResult({
    required this.receiverUserId,
    required this.receiverName,
    required this.fileId,
    required this.success,
    this.alreadyHas = false,
    this.error,
  });
}

class DownloadManager extends ChangeNotifier {
  final Map<String, DownloadTask> _tasks = {};
  final Map<String, List<TransferResult>> _transferResults = {};

  Map<String, DownloadTask> get tasks => Map.unmodifiable(_tasks);

  List<DownloadTask> get activeTasks =>
      _tasks.values.where((t) => t.status == DownloadStatus.downloading).toList();

  /// Downloads that failed or were cancelled (can be retried).
  List<DownloadTask> get stoppedTasks => _tasks.values
      .where((t) =>
          t.status == DownloadStatus.failed ||
          t.status == DownloadStatus.cancelled)
      .toList();

  List<DownloadTask> get completedTasks =>
      _tasks.values.where((t) => t.status == DownloadStatus.completed).toList();

  DownloadTask? getTask(String fileId) => _tasks[fileId];

  int successfulTransfers(String fileId) =>
      _transferResults[fileId]?.where((r) => r.success && !r.alreadyHas).length ?? 0;

  int alreadyHasCount(String fileId) =>
      _transferResults[fileId]?.where((r) => r.alreadyHas).length ?? 0;

  int failedTransfers(String fileId) =>
      _transferResults[fileId]?.where((r) => !r.success && !r.alreadyHas).length ?? 0;

  List<TransferResult> getTransferResults(String fileId) =>
      _transferResults[fileId] ?? [];

  List<TransferResult> get allTransferResults =>
      _transferResults.values.expand((list) => list).toList();

  void addTask(DownloadTask task) {
    _tasks[task.fileId] = task;
    notifyListeners();
  }

  void updateProgress(String fileId, int receivedBytes) {
    final task = _tasks[fileId];
    if (task != null) {
      task.receivedBytes = receivedBytes;
      notifyListeners();
    }
  }

  void markDownloading(String fileId) {
    final task = _tasks[fileId];
    if (task != null) {
      task.status = DownloadStatus.downloading;
      notifyListeners();
    }
  }

  void completeTask(String fileId) {
    final task = _tasks[fileId];
    if (task != null) {
      task.status = DownloadStatus.completed;
      task.receivedBytes = task.totalBytes;
      notifyListeners();
    }
  }

  void failTask(String fileId, String error) {
    final task = _tasks[fileId];
    if (task != null) {
      task.status = DownloadStatus.failed;
      task.error = error;
      notifyListeners();
    }
  }

  void cancelTask(String fileId) {
    final task = _tasks[fileId];
    if (task != null) {
      task.status = DownloadStatus.cancelled;
      notifyListeners();
    }
  }

  void removeTask(String fileId) {
    _tasks.remove(fileId);
    _transferResults.remove(fileId);
    notifyListeners();
  }

  /// Records [result], replacing an earlier result from the same receiver
  /// for the same transfer (e.g. a failure followed by a successful retry).
  void recordTransferResult(TransferResult result) {
    final list = _transferResults.putIfAbsent(result.fileId, () => []);
    list.removeWhere((r) => r.receiverUserId == result.receiverUserId);
    list.add(result);
    notifyListeners();
  }

  void clear() {
    _tasks.clear();
    _transferResults.clear();
    notifyListeners();
  }
}
