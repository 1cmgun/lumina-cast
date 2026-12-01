class WebDavSource {
  const WebDavSource({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.username,
    this.rootPath = '/',
    this.allowInsecureTls = false,
    this.createdAt,
  });

  final String id;
  final String name;
  final String baseUrl;
  final String username;
  final String rootPath;
  final bool allowInsecureTls;
  final DateTime? createdAt;

  String get normalizedBaseUrl {
    var url = baseUrl.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }

  String get normalizedRootPath {
    var p = rootPath.trim();
    if (p.isEmpty) return '/';
    if (!p.startsWith('/')) p = '/$p';
    return p;
  }

  Map<String, dynamic> toDbMap() {
    return {
      'id': id,
      'name': name,
      'base_url': normalizedBaseUrl,
      'username': username,
      'root_path': normalizedRootPath,
      'allow_insecure_tls': allowInsecureTls ? 1 : 0,
      'created_at': (createdAt ?? DateTime.now()).millisecondsSinceEpoch,
    };
  }

  factory WebDavSource.fromDbMap(Map<String, dynamic> map) {
    return WebDavSource(
      id: map['id'] as String,
      name: map['name'] as String,
      baseUrl: map['base_url'] as String,
      username: map['username'] as String? ?? '',
      rootPath: map['root_path'] as String? ?? '/',
      allowInsecureTls: (map['allow_insecure_tls'] as int? ?? 0) == 1,
      createdAt: map['created_at'] != null
          ? DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int)
          : null,
    );
  }
}

class WebDavEntry {
  const WebDavEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    this.size = 0,
    this.lastModified,
    this.contentType,
  });

  final String name;
  final String path;
  final bool isDirectory;
  final int size;
  final DateTime? lastModified;
  final String? contentType;

  String get extension {
    final idx = name.lastIndexOf('.');
    if (idx == -1 || idx == name.length - 1) return '';
    return name.substring(idx + 1).toLowerCase();
  }
}
