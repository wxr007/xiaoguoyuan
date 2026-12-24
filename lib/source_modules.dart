class SourceModule {
  const SourceModule({
    required this.id,
    required this.name,
    this.version = '',
    this.description = '',
    this.category = '',
    this.kind = '',
    this.hosts = const [],
    this.capabilities = const [],
    this.adult = false,
    this.installed = false,
    this.previous = '',
    this.token = '',
    this.error = '',
  });
  factory SourceModule.fromJson(Map<String, dynamic> json) => SourceModule(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '',
    version: json['version'] as String? ?? '',
    description: json['description'] as String? ?? '',
    category: json['category'] as String? ?? '',
    kind: json['kind'] as String? ?? '',
    hosts: (json['hosts'] as List? ?? const []).whereType<String>().toList(),
    capabilities: (json['capabilities'] as List? ?? const [])
        .whereType<String>()
        .toList(),
    adult: json['adult'] == true,
    installed: json['installed'] == true,
    previous: json['previous'] as String? ?? '',
    token: json['token'] as String? ?? '',
    error: json['error'] as String? ?? '',
  );
  final String id;
  final String name;
  final String version;
  final String description;
  final String category;
  final String kind;
  final List<String> hosts;
  final List<String> capabilities;
  final bool adult;
  final bool installed;
  final String previous;
  final String token;
  final String error;

  SourceModule withCategory(String value) => value.isEmpty || category.isNotEmpty
      ? this
      : SourceModule(
          id: id,
          name: name,
          version: version,
          description: description,
          category: value,
          kind: kind,
          hosts: hosts,
          capabilities: capabilities,
          adult: adult,
          installed: installed,
          previous: previous,
          token: token,
          error: error,
        );
}

class ModuleIndexEntry {
  const ModuleIndexEntry({
    required this.id,
    required this.name,
    required this.version,
    this.description = '',
    this.category = '',
    this.kind = '',
    this.repo = '',
    this.path = '',
    this.adult = false,
    this.bundled = false,
  });
  factory ModuleIndexEntry.fromJson(Map<String, dynamic> json) =>
      ModuleIndexEntry(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        version: json['version'] as String? ?? '',
        description: json['description'] as String? ?? '',
        category: json['category'] as String? ?? '',
        kind: json['kind'] as String? ?? '',
        repo: json['repo'] as String? ?? '',
        path: json['path'] as String? ?? '',
        adult: json['adult'] == true,
        bundled: json['bundled'] == true,
      );
  final String id;
  final String name;
  final String version;
  final String description;
  final String category;
  final String kind;
  final String repo;
  final String path;
  final bool adult;
  final bool bundled;
}

class ModuleRepositoryRecord {
  const ModuleRepositoryRecord({
    required this.url,
    required this.updatedAt,
    required this.count,
  });
  factory ModuleRepositoryRecord.fromJson(Map<String, dynamic> json) =>
      ModuleRepositoryRecord(
        url: json['url'] as String? ?? '',
        updatedAt: json['updatedAt'] as String? ?? '',
        count: json['count'] as int? ?? 0,
      );
  final String url;
  final String updatedAt;
  final int count;
}

class ModuleRepository {
  const ModuleRepository({
    required this.url,
    required this.official,
    required this.updatedAt,
    required this.count,
    required this.history,
  });
  factory ModuleRepository.fromJson(Map<String, dynamic> json) =>
      ModuleRepository(
        url: json['url'] as String? ?? '',
        official: json['official'] == true,
        updatedAt: json['updatedAt'] as String? ?? '',
        count: json['count'] as int? ?? 0,
        history: [
          for (final row in json['history'] as List? ?? const [])
            ModuleRepositoryRecord.fromJson(
              Map<String, dynamic>.from(row as Map),
            ),
        ],
      );
  final String url;
  final bool official;
  final String updatedAt;
  final int count;
  final List<ModuleRepositoryRecord> history;
  String get label => official ? '默认仓库' : url;
}

class ModuleStore {
  const ModuleStore(this.entries, {this.warning = '', this.repository});
  final List<ModuleIndexEntry> entries;
  final String warning;
  final ModuleRepository? repository;
}

bool isNewerModuleVersion(String latest, String installed) {
  List<int>? parse(String version) {
    final parts = version.split('.').map(int.tryParse).toList();
    return parts.length == 3 && !parts.contains(null)
        ? parts.cast<int>()
        : null;
  }

  final next = parse(latest);
  final current = parse(installed);
  if (next == null) return false;
  if (current == null) return latest != installed;
  for (var index = 0; index < 3; index++) {
    if (next[index] != current[index]) return next[index] > current[index];
  }
  return false;
}

const moduleCapabilityNames = {
  'search': '搜索',
  'account': '账号登录',
  'suggestions': '搜索联想',
  'recommendations': '推荐',
  'danmaku': '弹幕',
  'devices': '设备注册',
  'rankings': '榜单',
  'seasons': '分季',
  'cover': '封面',
  'metadata': '补充信息',
  'catalogState': '目录状态',
};

String? missingSourceHint(Map<String, int> counts, String unit) {
  final total = counts.values.fold(0, (sum, count) => sum + count);
  return total == 0 ? null : '有 $total $unit来自未安装的站源，在 我的 › 模块 安装后恢复显示';
}
