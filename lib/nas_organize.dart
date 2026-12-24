import 'dart:convert';

import 'download_merge.dart';
import 'local_store.dart';
import 'nas_upload.dart';
import 'webdav_client.dart';

class NasOrganizeResult {
  const NasOrganizeResult({
    this.moved = 0,
    this.skipped = 0,
    this.unrecognized = 0,
    this.failed = 0,
    this.failure = '',
  });

  final int moved;
  final int skipped;
  final int unrecognized;
  final int failed;
  final String failure;
}

final _seasonFolder = RegExp(r'^season\s*\d+$', caseSensitive: false);
const _videoExtensions = {'.mp4', '.mkv', '.m4v', '.ts', '.webm', '.mov'};

bool _ignoredDir(String name) =>
    name.isEmpty ||
    name.startsWith('.') ||
    name.startsWith('@') ||
    name.startsWith('#') ||
    name.startsWith(r'$');

/// 目录里含 Season NN、视频文件或 tvshow.nfo → 是一部剧。
bool _looksLikeShow(List<WebDavEntry> entries) {
  for (final entry in entries) {
    if (entry.isDirectory) {
      if (_seasonFolder.hasMatch(entry.name.trim())) return true;
      continue;
    }
    if (entry.name.toLowerCase() == 'tvshow.nfo') return true;
    final dot = entry.name.lastIndexOf('.');
    if (dot >= 0 &&
        _videoExtensions.contains(entry.name.substring(dot).toLowerCase())) {
      return true;
    }
  }
  return false;
}

/// 把 NAS 根目录下的剧文件夹按 `tvshow.nfo` 里的站源名移到 `站源名/剧名/`。
///
/// 只处理根目录下的剧：已经在分类目录里的不动，没有 nfo 或没写站源的保持原位。
Future<NasOrganizeResult> organizeNasLibrary(
  LocalStore store, {
  void Function(int done, int total)? onProgress,
}) async {
  final client = nasClient(store);
  if (client == null) throw WebDavException('请先在设置中配置 NAS 地址');
  final root = await client.list('');
  final shows = <String>[];
  for (final entry in root) {
    if (!entry.isDirectory || _ignoredDir(entry.name)) continue;
    List<WebDavEntry> children;
    try {
      children = await client.list(entry.name);
    } catch (_) {
      continue;
    }
    if (_looksLikeShow(children)) shows.add(entry.name);
  }
  var moved = 0;
  var skipped = 0;
  var unrecognized = 0;
  var failed = 0;
  String? firstFailure;
  onProgress?.call(0, shows.length);
  for (var index = 0; index < shows.length; index++) {
    final name = shows[index];
    onProgress?.call(index, shows.length);
    try {
      final nfo = await _readNfo(client, '$name/tvshow.nfo');
      final source = nfo == null ? '' : _xmlText(nfo, 'source').trim();
      final category = source.isEmpty ? '' : safeFileName(source);
      if (category.isEmpty || category == name) {
        unrecognized++;
        continue;
      }
      final target = '$category/$name';
      if (await client.exists(target)) {
        skipped++;
        continue;
      }
      await client.ensureDirectory(category);
      await client.move(name, target);
      await store.rewriteNasUploadRemote('$name/', '$target/');
      moved++;
    } catch (error) {
      failed++;
      firstFailure ??= '$name：$error';
    }
    onProgress?.call(index + 1, shows.length);
  }
  return NasOrganizeResult(
    moved: moved,
    skipped: skipped,
    unrecognized: unrecognized,
    failed: failed,
    failure: firstFailure ?? '',
  );
}

Future<String?> _readNfo(WebDavClient client, String path) async {
  try {
    final bytes = await client.download(path);
    return utf8.decode(bytes, allowMalformed: true);
  } on WebDavException catch (error) {
    if (error.status == 404) return null;
    rethrow;
  }
}

String _xmlText(String xml, String tag) {
  final match = RegExp(
    '<$tag\\s*>([\\s\\S]*?)</$tag>',
    caseSensitive: false,
  ).firstMatch(xml);
  if (match == null) return '';
  return _unescapeXml(match.group(1)!.trim());
}

String _unescapeXml(String value) => value
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');
