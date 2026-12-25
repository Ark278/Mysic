/// The apps under test are phone apps, so they are told they run on Android.
abstract final class Platform {
  static const int numberOfProcessors = 8;
  static const String pathSeparator = '/';
  static const String operatingSystem = 'android';
  static const String operatingSystemVersion = 'Browser tester';
  static const String localHostname = 'localhost';
  static const String version = 'browser tester';
  static const String localeName = 'en_US';
  static const bool isLinux = false;
  static const bool isMacOS = false;
  static const bool isWindows = false;
  static const bool isAndroid = true;
  static const bool isIOS = false;
  static const bool isFuchsia = false;
  static const Map<String, String> environment = {};
  static const String executable = '';
  static const String resolvedExecutable = '';
  static Uri get script => Uri();
  static const List<String> executableArguments = [];
  static const String? packageConfig = null;
  static const String lineTerminator = '\n';
}
