/// 本地记录的“已上传到 NAS”标记。
///
/// 同一条分集按站源、剧集 id、集数定位，并记录上传时的文件字节数：
/// 尺寸变化（重新下载或重新转换）时标记自动失效，需要重新上传。
class NasUploadMark {
  const NasUploadMark({
    required this.size,
    required this.remote,
    required this.at,
  });

  final int size;
  final String remote;
  final int at;

  static String keyOf(String source, String drama, int number) =>
      '$source/$drama/$number';

  bool matchesFile(int bytes, String path) => size == bytes && remote == path;

  Map<String, Object?> toJson() => {'size': size, 'remote': remote, 'at': at};

  static NasUploadMark? fromJson(Object? value) {
    if (value is! Map) return null;
    final size = value['size'];
    final at = value['at'];
    final remote = value['remote'];
    if (size is! num || remote is! String) return null;
    return NasUploadMark(
      size: size.toInt(),
      remote: remote,
      at: at is num ? at.toInt() : 0,
    );
  }
}
