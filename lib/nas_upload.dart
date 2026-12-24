import 'dart:io';
import 'dart:math' as math;

import 'core_bridge.dart';
import 'download_merge.dart';
import 'local_store.dart';
import 'models.dart';
import 'nas_upload_mark.dart';
import 'webdav_client.dart';

/// 一集在上传过程中的阶段，用于在「上传」列表里逐条显示状态。
enum NasUploadPhase { start, existing, uploaded, skipped, failed }

typedef NasUploadEventCallback =
    void Function(DownloadJob job, NasUploadPhase phase, String message, int bytes);

class NasUploadResult {
  const NasUploadResult({
    required this.uploaded,
    required this.existing,
    required this.skipped,
    required this.failures,
    this.cancelled = false,
    this.bytes = 0,
  });

  final int uploaded;
  final int existing;
  final int skipped;
  final Map<String, String> failures;
  final bool cancelled;
  final int bytes;

  bool get ok => failures.isEmpty;
}

/// 一次批量上传的进度：既有整批的字节百分比，也有当前这一集的百分比。
class NasUploadProgress {
  const NasUploadProgress({
    required this.done,
    required this.total,
    required this.label,
    required this.sent,
    required this.size,
    required this.bytesDone,
    required this.bytesTotal,
  });

  /// 已处理完的集数（含跳过、已存在）。
  final int done;

  /// 本次要处理的集数。
  final int total;

  /// 当前这一集的标题。
  final String label;

  /// 当前这一集已发出的字节数。
  final int sent;

  /// 当前这一集的总字节数。
  final int size;

  /// 整批已完成的字节数（含当前集已发送的部分）。
  final int bytesDone;

  /// 整批的字节总数；未知时按集数估算。
  final int bytesTotal;

  double get percent => bytesTotal > 0
      ? (bytesDone / bytesTotal).clamp(0.0, 1.0)
      : total > 0
      ? (done / total).clamp(0.0, 1.0)
      : 0.0;

  double get currentPercent =>
      size > 0 ? (sent / size).clamp(0.0, 1.0) : 0.0;
}

/// NAS 上剧集所在目录：`站源显示名/剧名`，分类为空时就是 `剧名`。
String nasShowDir(Drama drama, {String category = ''}) {
  final title = safeFileName(drama.title);
  final group = category.trim().isEmpty ? '' : safeFileName(category);
  return group.isEmpty || group == title ? title : '$group/$title';
}

String nasSeasonFolder(String showDir) => '$showDir/Season 01';

String nasPosterPath(String showDir) => '$showDir/poster.jpg';

String nasNfoPath(String showDir) => '$showDir/tvshow.nfo';

String nasEpisodePath(String showDir, int number) {
  final episode = '$number'.padLeft(2, '0');
  return '$showDir/Season 01/S01E$episode.mp4';
}

/// 只按剧名拼的路径（没有分类前缀）。
String nasRelativePath(Drama drama, int number) =>
    nasEpisodePath(nasShowDir(drama), number);

String nasShowNfo(
  Drama drama, {
  int episodes = 0,
  int bytes = 0,
  String source = '',
}) {
  final buffer = StringBuffer('<?xml version="1.0" encoding="utf-8"?>\n');
  buffer.writeln('<tvshow>');
  buffer.writeln('  <title>${_escape(drama.title)}</title>');
  final plot = drama.description.trim();
  if (plot.isNotEmpty) buffer.writeln('  <plot>${_escape(plot)}</plot>');
  final genre = drama.category.trim();
  if (genre.isNotEmpty) buffer.writeln('  <genre>${_escape(genre)}</genre>');
  final year = _year(drama.onlineDate);
  if (year > 0) buffer.writeln('  <year>$year</year>');
  final score = drama.score.trim();
  if (score.isNotEmpty) buffer.writeln('  <rating>${_escape(score)}</rating>');
  if (episodes > 0) buffer.writeln('  <episodecount>$episodes</episodecount>');
  if (bytes > 0) buffer.writeln('  <size>${_size(bytes)}</size>');
  if (source.isNotEmpty) buffer.writeln('  <source>${_escape(source)}</source>');
  for (final tag in drama.tags.take(10)) {
    final value = tag.trim();
    if (value.isNotEmpty) buffer.writeln('  <tag>${_escape(value)}</tag>');
  }
  buffer.writeln('</tvshow>');
  return buffer.toString();
}

String _size(int bytes) {
  if (bytes < 1 << 20) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1 << 30) return '${(bytes / (1 << 20)).toStringAsFixed(1)} MB';
  return '${(bytes / (1 << 30)).toStringAsFixed(2)} GB';
}

String _escape(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

int _year(String onlineDate) {
  final match = RegExp(r'(?:19|20)\d{2}').firstMatch(onlineDate);
  return int.tryParse(match?.group(0) ?? '') ?? 0;
}

WebDavClient? nasClient(LocalStore store) {
  if (!store.nasConfigured) return null;
  return WebDavClient(
    baseUrl: store.nasUrl,
    username: store.nasUser,
    password: store.nasPassword,
    root: store.nasRoot,
  );
}

Future<NasUploadResult> uploadToNas(
  AppRepository repository,
  LocalStore store,
  List<DownloadJob> jobs, {
  bool skipUploaded = true,
  bool Function()? cancelled,
  void Function(NasUploadProgress progress)? onProgress,
  NasUploadEventCallback? onEvent,
}) async {
  final client = nasClient(store);
  if (client == null) throw WebDavException('请先在设置中配置 NAS 地址');
  var uploaded = 0;
  var existing = 0;
  var skipped = 0;
  var bytes = 0;
  var stopped = false;
  final failures = <String, String>{};

  final groups = <String, List<DownloadJob>>{};
  for (final job in jobs) {
    groups.putIfAbsent(job.drama.id, () => <DownloadJob>[]).add(job);
  }

  // 预估总量用下载记录里的成品大小，实际读取到文件后再校正。
  var expected = 0;
  for (final job in jobs) {
    if (job.state == 'completed') expected += job.bytes;
  }
  var done = 0;
  var bytesDone = 0;
  var currentLabel = '';
  var currentSent = 0;
  var currentSize = 0;
  var lastEmit = DateTime.fromMillisecondsSinceEpoch(0);

  void emit({bool force = false}) {
    final now = DateTime.now();
    if (!force && now.difference(lastEmit).inMilliseconds < 200) return;
    lastEmit = now;
    onProgress?.call(
      NasUploadProgress(
        done: done,
        total: jobs.length,
        label: currentLabel,
        sent: currentSent,
        size: currentSize,
        bytesDone: bytesDone + currentSent,
        bytesTotal: math.max(expected, bytesDone + currentSize),
      ),
    );
  }

  for (final group in groups.values) {
    if (cancelled?.call() ?? false) {
      stopped = true;
      break;
    }
    final drama = group.first.drama;
    final showDir = await _resolveNasShowDir(
      client,
      store,
      drama,
      group,
      bySource: store.nasUploadBySource,
    );
    try {
      await client.ensureDirectory(nasSeasonFolder(showDir));
    } catch (error) {
      for (final job in group) {
        failures['${drama.title} 第 ${job.episode.number} 集'] = '$error';
      }
      done += group.length;
      emit(force: true);
      continue;
    }

    try {
      final poster = nasPosterPath(showDir);
      if (!await client.exists(poster)) {
        final path = await repository.cover(drama);
        final file = File(path);
        if (await file.exists()) await client.uploadFile(poster, file);
      }
    } catch (_) {}

    try {
      final episodes = group.length;
      final groupBytes = group.fold<int>(0, (sum, job) => sum + job.bytes);
      final source = SourceSite.byId(drama.source).name;
      await client.uploadText(
        nasNfoPath(showDir),
        nasShowNfo(
          drama,
          episodes: episodes,
          bytes: groupBytes,
          source: source,
        ),
      );
    } catch (_) {}

    for (final job in group) {
      if (cancelled?.call() ?? false) {
        stopped = true;
        break;
      }
      final label = '${drama.title} 第 ${job.episode.number} 集';
      currentLabel = label;
      currentSent = 0;
      currentSize = 0;
      onEvent?.call(job, NasUploadPhase.start, '', 0);
      emit(force: true);
      try {
        if (job.state != 'completed') {
          skipped++;
          onEvent?.call(job, NasUploadPhase.skipped, '还没下载完成', 0);
          continue;
        }
        final plan = await repository.localPlayback(drama, job.episode);
        if (plan == null || !plan.local) {
          skipped++;
          expected -= job.bytes;
          onEvent?.call(job, NasUploadPhase.skipped, '找不到本地视频', 0);
          continue;
        }
        final file = File(plan.url);
        if (!await file.exists()) {
          skipped++;
          expected -= job.bytes;
          onEvent?.call(job, NasUploadPhase.skipped, '找不到本地视频', 0);
          continue;
        }
        final length = await file.length();
        final relative = nasEpisodePath(showDir, job.episode.number);
        currentSize = length;
        currentSent = 0;
        expected = math.max(expected - job.bytes + length, bytesDone + length);
        // 本地标记和实际文件大小一致时可以信任：不用再问 NAS 有没有。
        // 自动上传按标记跳过（skipUploaded）；手动上传只省掉查询，照旧覆盖上传。
        final mark = store.nasUploadMark(drama, job.episode.number);
        final trusted =
            mark != null && mark.remote == relative && mark.size == length;
        if (trusted && skipUploaded) {
          existing++;
          bytesDone += length;
          onEvent?.call(job, NasUploadPhase.existing, '之前已上传过', length);
          emit(force: true);
          continue;
        }
        emit(force: true);
        if (!trusted && await client.exists(relative)) {
          existing++;
          bytesDone += length;
          await _mark(store, drama, job.episode.number, length, relative);
          onEvent?.call(job, NasUploadPhase.existing, 'NAS 上已经有这一集', length);
          emit(force: true);
          continue;
        }
        await client.uploadFile(
          relative,
          file,
          onProgress: (sent, total) {
            currentSent = sent;
            if (total > 0) currentSize = total;
            emit();
          },
        );
        uploaded++;
        bytes++;
        bytesDone += length;
        currentSent = 0;
        currentSize = 0;
        await _mark(store, drama, job.episode.number, length, relative);
        onEvent?.call(job, NasUploadPhase.uploaded, '', length);
        emit(force: true);
      } catch (error) {
        failures[label] = '$error';
        onEvent?.call(job, NasUploadPhase.failed, '$error', 0);
      } finally {
        done++;
      }
    }
    if (stopped) break;
  }

  currentLabel = '';
  currentSent = 0;
  currentSize = 0;
  if (!stopped) {
    done = jobs.length;
    bytesDone = math.max(bytesDone, expected);
    expected = bytesDone;
  }
  lastEmit = DateTime.fromMillisecondsSinceEpoch(0);
  emit(force: true);
  return NasUploadResult(
    uploaded: uploaded,
    existing: existing,
    skipped: skipped,
    failures: failures,
    cancelled: stopped,
    bytes: bytes,
  );
}

typedef NasVerifyResult = ({
  int checked,
  int missing,
  Map<String, String> failures,
});

/// 拿本地「已上传」标记去 NAS 上核对一遍：远端已经没有的集，把标记清掉。
///
/// 只查有标记的集，手动触发，不参与日常上传流程。
Future<NasVerifyResult> verifyNasUploads(
  LocalStore store,
  Iterable<DownloadJob> jobs, {
  void Function(int done, int total)? onProgress,
}) async {
  final client = nasClient(store);
  if (client == null) throw WebDavException('请先在设置中配置 NAS 地址');
  final targets = [
    for (final job in jobs)
      if (job.state == 'completed' && store.nasUploaded(job)) job,
  ];
  var checked = 0;
  var missing = 0;
  final failures = <String, String>{};
  final gone = <(Drama, int)>[];
  onProgress?.call(0, targets.length);
  for (var index = 0; index < targets.length; index++) {
    final job = targets[index];
    try {
      final relative =
          store.nasUploadMark(job.drama, job.episode.number)?.remote ??
          nasRelativePath(job.drama, job.episode.number);
      if (await client.exists(relative)) {
        checked++;
      } else {
        missing++;
        gone.add((job.drama, job.episode.number));
      }
    } catch (error) {
      failures['${job.drama.title} 第 ${job.episode.number} 集'] = '$error';
    }
    onProgress?.call(index + 1, targets.length);
  }
  if (gone.isNotEmpty) await store.forgetNasUploads(gone);
  return (checked: checked, missing: missing, failures: failures);
}

Future<void> _mark(
  LocalStore store,
  Drama drama,
  int number,
  int size,
  String remote,
) async {
  try {
    await store.markNasUpload(
      drama,
      number,
      NasUploadMark(
        size: size,
        remote: remote,
        at: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  } catch (_) {}
}

/// 从单集远端路径推出剧目录：`红果/剧名/Season 01/S01E01.mp4` → `红果/剧名`。
String _showDirFromRemote(String remote) {
  final parts = [
    for (final part in remote.split('/'))
      if (part.isNotEmpty) part,
  ];
  if (parts.length < 3) return '';
  if (parts[parts.length - 2] != 'Season 01') return '';
  if (!parts.last.startsWith('S01E')) return '';
  return parts.sublist(0, parts.length - 2).join('/');
}

Future<bool> _nasExists(WebDavClient client, String relative) async {
  try {
    return await client.exists(relative);
  } catch (_) {
    return false;
  }
}

/// 决定这次传到 NAS 的剧目录：优先沿用上次的/已有目录（不重复建剧），
/// 都没有时按设置放进「站源/剧名」或「剧名」。
Future<String> _resolveNasShowDir(
  WebDavClient client,
  LocalStore store,
  Drama drama,
  List<DownloadJob> jobs, {
  required bool bySource,
}) async {
  final title = safeFileName(drama.title);
  // 1. 本地标记记住了上次的远端位置，用户手动挪过分类也照着它来。
  for (final job in jobs) {
    final mark = store.nasUploadMark(drama, job.episode.number);
    if (mark == null) continue;
    final dir = _showDirFromRemote(mark.remote);
    if (dir.isNotEmpty && await _nasExists(client, dir)) return dir;
  }
  final rawSource = SourceSite.byId(drama.source).name.trim();
  final sourceName = rawSource.isEmpty ? '' : safeFileName(rawSource);
  final preferred = bySource && sourceName.isNotEmpty && sourceName != title
      ? '$sourceName/$title'
      : title;
  if (await _nasExists(client, preferred)) return preferred;
  if (preferred != title && await _nasExists(client, title)) return title;
  // 2. 可能已经在某个分类目录里（手动分的）：扫一遍根目录的一级目录。
  try {
    final entries = await client.list('');
    for (final entry in entries) {
      if (!entry.isDirectory) continue;
      final name = entry.name;
      if (name == title ||
          name.startsWith('.') ||
          name.startsWith('@') ||
          name.startsWith('#') ||
          name.startsWith(r'$')) {
        continue;
      }
      final candidate = '$name/$title';
      if (await _nasExists(client, candidate)) return candidate;
    }
  } catch (_) {}
  return preferred;
}
