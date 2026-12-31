class AppConstants {
  AppConstants._();

  static const String appName = 'LuminaCast';

  /// 与 pubspec.yaml 的 version 保持一致，显示在设置页与投屏诊断行里，
  /// 方便确认手机上装的是哪一版。
  static const String appVersion = '1.0.13+14';
  static const String tmdbBaseUrl = 'https://api.themoviedb.org/3';
  static const String tmdbImageBaseUrl = 'https://image.tmdb.org/t/p';
  static const String secureTmdbKey = 'tmdb_api_key';
  static const String secureTmdbBaseUrl = 'tmdb_base_url';
  static const String secureScrapeSource = 'scrape_source_mode';

  /// Bangumi 番组计划 — free, no key, reachable from mainland China.
  static const String bangumiBaseUrl = 'https://api.bgm.tv';

  static const Set<String> videoExtensions = {
    'mp4',
    'mkv',
    'avi',
    'mov',
    'm4v',
    'ts',
    'm2ts',
    'webm',
    'flv',
    'wmv',
    'rmvb',
    'iso',
  };

  static const Set<String> subtitleExtensions = {
    'srt',
    'ass',
    'ssa',
    'vtt',
    'sub',
  };

  /// Kodi / Infuse style metadata sidecar.
  static const String nfoExtension = 'nfo';

  /// TV / Cast devices typically handle these containers directly via HTTP proxy.
  static const Set<String> directPlayExtensions = {
    'mp4',
    'm4v',
    'mov',
    'ts',
    'webm',
  };

  static String mimeTypeForExt(String ext) {
    switch (ext.toLowerCase()) {
      case 'mp4':
      case 'm4v':
        return 'video/mp4';
      case 'mkv':
        return 'video/x-matroska';
      case 'mov':
        return 'video/quicktime';
      case 'ts':
      case 'm2ts':
        return 'video/mp2t';
      case 'webm':
        return 'video/webm';
      case 'avi':
        return 'video/x-msvideo';
      case 'flv':
        return 'video/x-flv';
      case 'm3u8':
        return 'application/vnd.apple.mpegurl';
      case 'vtt':
        return 'text/vtt';
      case 'srt':
        return 'application/x-subrip';
      case 'ass':
      case 'ssa':
        return 'text/x-ssa';
      default:
        return 'application/octet-stream';
    }
  }
}
