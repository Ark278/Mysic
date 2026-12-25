// Android's usual folders for package:path_provider.
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void register() => PathProviderPlatform.instance = _Paths();

class _Paths extends PathProviderPlatform {
  @override
  Future<String?> getTemporaryPath() async => '/data/user/0/app/cache';
  @override
  Future<String?> getApplicationCachePath() async => '/data/user/0/app/cache';
  @override
  Future<String?> getApplicationSupportPath() async => '/data/user/0/app/files';
  @override
  Future<String?> getApplicationDocumentsPath() async => '/data/user/0/app/files';
  @override
  Future<String?> getExternalStoragePath() async => '/storage/emulated/0';
  @override
  Future<String?> getDownloadsPath() async => '/storage/emulated/0/Download';
  @override
  Future<List<String>?> getExternalCachePaths() async => ['/data/user/0/app/cache'];
  @override
  Future<List<String>?> getExternalStoragePaths({StorageDirectory? type}) async => ['/storage/emulated/0'];
}
