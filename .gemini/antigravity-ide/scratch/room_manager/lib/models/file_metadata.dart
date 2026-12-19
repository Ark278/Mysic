class FileMetadata {
  final String fileId;
  final String fileName;
  final int fileSize;
  final String sha256Hash;
  final int transferPort;
  final String senderUserId;
  final String senderName;
  final String? senderIp;

  final String? authToken;

  const FileMetadata({
    required this.fileId,
    required this.fileName,
    required this.fileSize,
    required this.sha256Hash,
    required this.transferPort,
    required this.senderUserId,
    required this.senderName,
    this.senderIp,
    this.authToken,
  });

  Map<String, dynamic> toJson() => {
    'fileId': fileId,
    'fileName': fileName,
    'fileSize': fileSize,
    'sha256Hash': sha256Hash,
    'transferPort': transferPort,
    'senderUserId': senderUserId,
    'senderName': senderName,
    if (senderIp != null) 'senderIp': senderIp,
    if (authToken != null) 'authToken': authToken,
  };

  factory FileMetadata.fromJson(Map<String, dynamic> json) => FileMetadata(
    fileId: json['fileId'] as String,
    fileName: json['fileName'] as String,
    fileSize: json['fileSize'] as int,
    sha256Hash: json['sha256Hash'] as String,
    transferPort: json['transferPort'] as int,
    senderUserId: json['senderUserId'] as String,
    senderName: json['senderName'] as String? ?? json['senderUserId'] as String,
    senderIp: json['senderIp'] as String?,
    authToken: json['authToken'] as String?,
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is FileMetadata &&
        other.fileId == fileId &&
        other.fileName == fileName &&
        other.fileSize == fileSize &&
        other.sha256Hash == sha256Hash &&
        other.transferPort == transferPort &&
        other.senderUserId == senderUserId &&
        other.authToken == authToken;
  }

  @override
  int get hashCode => Object.hash(fileId, fileName, fileSize, sha256Hash, transferPort, senderUserId, authToken);
}
