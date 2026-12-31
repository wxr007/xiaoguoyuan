import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min_gpl/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

const _previewIntervals = [
  Duration(minutes: 4),
  Duration(minutes: 2),
  Duration(minutes: 1),
];
const _previewOffset = Duration(minutes: 2);
const _previewLimit = 120;
const _previewConcurrency = 2;
const _clipConcurrency = 2;
const _thumbnailWidth = 320;
const _clipWidth = 220;
const _clipSeconds = 2;
const _clipFilter =
    'fps=6,scale=$_clipWidth:-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4';
const _manifestVersion = 2;

enum PreviewState { pending, loading, ready, failed }

enum PreviewClipState { none, loading, ready, failed }

class PlaybackPreview {
  PlaybackPreview({
    required this.index,
    required this.start,
    required this.end,
    this.state = PreviewState.pending,
    this.file,
    this.clip,
    this.clipState = PreviewClipState.none,
  });

  final int index;
  final Duration start;
  final Duration end;
  PreviewState state;
  String? file;
  String? clip;
  PreviewClipState clipState;
}

class _PreviewError implements Exception {
  _PreviewError(this.message);
  final String message;
}

class _Cancelled implements Exception {
  const _Cancelled();
}

class _HlsKey {
  const _HlsKey({required this.method, required this.uri, required this.iv});
  final String method;
  final String? uri;
  final String? iv;
}

class _HlsSegment {
  _HlsSegment({
    required this.index,
    required this.start,
    required this.end,
    required this.duration,
    required this.uri,
    this.key,
    this.mapUri,
    this.byteRange,
  });

  final int index;
  final Duration start;
  final Duration end;
  final Duration duration;
  final Uri uri;
  final _HlsKey? key;
  final Uri? mapUri;
  final ({int length, int offset})? byteRange;
}

class _HlsPlaylist {
  _HlsPlaylist({
    required this.duration,
    required this.segments,
    required this.complete,
  });

  final Duration duration;
  final List<_HlsSegment> segments;
  final bool complete;
}

class _PreviewSlot {
  _PreviewSlot({required this.item, this.segment});
  final PlaybackPreview item;
  _HlsSegment? segment;
  String get fileName => 'thumb_${item.index}_${item.start.inMilliseconds}.jpg';
  String get clipFileName =>
      'clip_${item.index}_${item.start.inMilliseconds}.gif';
}

class PlaybackPreviews extends ChangeNotifier {
  List<PlaybackPreview> _items = const [];
  List<_PreviewSlot> _slots = const [];
  String _cacheKey = '';
  String _source = '';
  String _cachePath = '';
  bool _local = false;
  double _fallbackDuration = 0;
  Duration _duration = Duration.zero;
  int _level = 0;
  bool _busy = false;
  String? _error;
  int _generation = 0;
  bool _disposed = false;
  HttpClient? _client;
  _HlsPlaylist? _playlist;
  final Set<int> _ffmpegSessions = {};
  final Map<PlaybackPreview, Future<String?>> _clipJobs = {};
  int _clipActive = 0;
  final List<Completer<void>> _clipWaiters = [];

  List<PlaybackPreview> get items => _items;
  bool get loading => _busy;
  int get level => _level;
  String get intervalLabel => switch (_level) {
    0 => '每 4 分钟',
    1 => '每 2 分钟',
    _ => '每 1 分钟',
  };
  String? get error => _error;
  int get readyCount =>
      _items.where((item) => item.state == PreviewState.ready).length;
  bool get canAddMore =>
      _level < _previewIntervals.length - 1 &&
      _duration > Duration.zero &&
      _sampleTargets(_duration, level: _level + 1).length >
          _sampleTargets(_duration, level: _level).length;

  static Future<void> clearCache() async {
    try {
      final root = Directory(
        path.join((await getApplicationCacheDirectory()).path, 'previews'),
      );
      if (await root.exists()) await root.delete(recursive: true);
    } catch (_) {}
  }

  Future<void> load({
    required String cacheKey,
    required String source,
    required bool local,
    double fallbackDuration = 0,
    bool force = false,
  }) async {
    if (_disposed) return;
    if (!force &&
        cacheKey == _cacheKey &&
        source == _source &&
        (_busy || _items.isNotEmpty || _error != null)) {
      return;
    }
    final generation = ++_generation;
    _cancelActive();
    _clipJobs.clear();
    final hadLevel = cacheKey == _cacheKey ? _level : 0;
    _cacheKey = cacheKey;
    _source = source;
    _local = local;
    _fallbackDuration = fallbackDuration;
    _items = const [];
    _slots = const [];
    _cachePath = '';
    _duration = Duration.zero;
    _level = 0;
    _playlist = null;
    _busy = true;
    _error = null;
    _notify(generation);
    try {
      final directory = await _directory(cacheKey);
      _ensure(generation);
      _cachePath = directory.path;
      final restored = await _restoreManifest(directory.path);
      _ensure(generation);
      _level = restored.hasManifest ? restored.level : hadLevel;
      if (restored.duration > Duration.zero) _duration = restored.duration;
      if (restored.complete) {
        _slots = [for (final item in restored.items) _PreviewSlot(item: item)];
        _items = restored.items;
        _busy = false;
        _notify(generation);
        return;
      }
      if (restored.items.isNotEmpty) {
        _slots = [for (final item in restored.items) _PreviewSlot(item: item)];
        _items = restored.items;
        _notify(generation);
      }
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      _client = client;
      late Duration duration;
      late List<_PreviewSlot> slots;
      if (_local) {
        duration = await _localDuration();
        _ensure(generation);
        if (duration <= Duration.zero) {
          throw _PreviewError('无法获取视频时长');
        }
        slots = _timedSlots(duration);
      } else if (_isHls(source)) {
        final playlist = await _loadHls(generation, client, source);
        _ensure(generation);
        _checkSupported(playlist);
        _playlist = playlist;
        duration = playlist.duration;
        slots = _playlistSlots(playlist);
      } else {
        final seconds = _fallbackDuration > 0
            ? _fallbackDuration
            : await _probeDuration(source);
        _ensure(generation);
        duration = Duration(milliseconds: (seconds * 1000).round());
        if (duration <= Duration.zero) throw _PreviewError('无法获取视频时长');
        slots = _timedSlots(duration);
      }
      _duration = duration;
      for (final slot in slots) {
        if (slot.item.state == PreviewState.ready) continue;
        final file = File(path.join(directory.path, slot.fileName));
        if (await file.exists() && await file.length() > 0) {
          slot.item
            ..state = PreviewState.ready
            ..file = file.path;
        }
      }
      _ensure(generation);
      _slots = slots;
      _items = [for (final slot in slots) slot.item];
      _notify(generation);
      final pending =
          slots.where((slot) => slot.item.state != PreviewState.ready).length;
      if (pending > 0) {
        await _work(generation, client, directory.path, slots);
        _ensure(generation);
      }
      await _writeManifest(directory.path, duration, slots);
      _ensure(generation);
      _busy = false;
      _notify(generation);
    } on _Cancelled {
      return;
    } catch (error) {
      if (generation != _generation) return;
      _busy = false;
      _error = error is _PreviewError ? error.message : '预览生成失败，请稍后重试';
      _notify(generation);
    }
  }

  void reload() {
    if (_disposed || _cacheKey.isEmpty || _source.isEmpty) return;
    unawaited(
      load(
        cacheKey: _cacheKey,
        source: _source,
        local: _local,
        fallbackDuration: _fallbackDuration,
        force: true,
      ),
    );
  }

  void clear() {
    ++_generation;
    _cancelActive();
    _clipJobs.clear();
    _cacheKey = '';
    _source = '';
    _cachePath = '';
    _local = false;
    _fallbackDuration = 0;
    _duration = Duration.zero;
    _level = 0;
    _playlist = null;
    _items = const [];
    _slots = const [];
    _busy = false;
    _error = null;
    if (!_disposed) notifyListeners();
  }

  Future<void> addMore() async {
    if (_disposed ||
        _level >= _previewIntervals.length - 1 ||
        _busy ||
        _items.isEmpty) {
      return;
    }
    final directory = _cachePath;
    if (directory.isEmpty) return;
    final generation = _generation;
    final previousLevel = _level;
    _level++;
    final existing = <int, PlaybackPreview>{
      for (final item in _items) item.start.inMilliseconds: item,
    };
    late List<_PreviewSlot> slots;
    try {
      if (_local || !_isHls(_source)) {
        slots = _timedSlots(_duration);
      } else {
        var playlist = _playlist;
        if (playlist == null) {
          final client = _client ??
              (HttpClient()..connectionTimeout = const Duration(seconds: 10));
          _client = client;
          playlist = await _loadHls(generation, client, _source);
          _ensure(generation);
          _checkSupported(playlist);
          _playlist = playlist;
        }
        slots = _playlistSlots(playlist);
      }
    } on _Cancelled {
      return;
    } catch (error) {
      if (generation != _generation) return;
      _level = previousLevel;
      _error = error is _PreviewError ? error.message : '预览生成失败，请稍后重试';
      _notify(generation);
      return;
    }
    if (generation != _generation) return;
    final merged = <_PreviewSlot>[];
    final reused = <PlaybackPreview>{};
    for (final slot in slots) {
      final old = existing[slot.item.start.inMilliseconds];
      if (old != null && reused.add(old)) {
        merged.add(_PreviewSlot(item: old, segment: slot.segment));
        continue;
      }
      final file = File(path.join(directory, slot.fileName));
      if (await file.exists() && await file.length() > 0) {
        slot.item
          ..state = PreviewState.ready
          ..file = file.path;
      }
      merged.add(slot);
    }
    if (generation != _generation) return;
    _slots = merged;
    _items = [for (final slot in merged) slot.item];
    _error = null;
    _busy = true;
    _notify(generation);
    await _work(generation, _client, directory, merged);
    if (generation != _generation) return;
    _busy = false;
    _notify(generation);
    await _writeManifest(directory, _duration, merged);
  }

  Future<String?> ensureClip(PlaybackPreview item) {
    if (_disposed) return Future.value(null);
    final existing = _clipJobs[item];
    if (existing != null) return existing;
    final job = _ensureClip(item);
    _clipJobs[item] = job;
    return job.whenComplete(() {
      if (identical(_clipJobs[item], job)) _clipJobs.remove(item);
    });
  }

  Future<void> _acquireClipSlot() async {
    if (_clipActive < _clipConcurrency) {
      _clipActive++;
      return;
    }
    final waiter = Completer<void>();
    _clipWaiters.add(waiter);
    await waiter.future;
  }

  void _releaseClipSlot() {
    if (_clipWaiters.isNotEmpty) {
      final waiter = _clipWaiters.removeAt(0);
      if (!waiter.isCompleted) waiter.complete();
      return;
    }
    if (_clipActive > 0) _clipActive--;
  }

  Future<String?> _ensureClip(PlaybackPreview item) async {
    final directory = _cachePath;
    if (_disposed || directory.isEmpty || item.state != PreviewState.ready) {
      return null;
    }
    final generation = _generation;
    final target = path.join(
      directory,
      'clip_${item.index}_${item.start.inMilliseconds}.gif',
    );
    final cached = File(target);
    if (await cached.exists() && await cached.length() > 0) {
      item
        ..clip = target
        ..clipState = PreviewClipState.ready;
      _notify(generation);
      return target;
    }
    _PreviewSlot? slot;
    for (final candidate in _slots) {
      if (identical(candidate.item, item)) {
        slot = candidate;
        break;
      }
    }
    if (slot == null) return null;
    item.clipState = PreviewClipState.loading;
    _notify(generation);
    await _acquireClipSlot();
    final work = Directory(
      path.join(
        directory,
        'clip_work_${item.index}_${item.start.inMilliseconds}',
      ),
    );
    try {
      _ensure(generation);
      await work.create(recursive: true);
      final output = path.join(work.path, 'clip.gif');
      if (_local) {
        await _seekClip(generation, item, output, input: _source, local: true);
      } else if (_isHls(_source)) {
        var httpClient = _client;
        if (httpClient == null) {
          httpClient = HttpClient()
            ..connectionTimeout = const Duration(seconds: 10);
          _client = httpClient;
        }
        var playlist = _playlist;
        if (playlist == null) {
          final loaded = await _loadHls(generation, httpClient, _source);
          _ensure(generation);
          _checkSupported(loaded);
          _playlist = loaded;
          playlist = loaded;
        }
        slot.segment ??= _segmentFor(playlist, item);
        final segment = slot.segment;
        if (segment == null) throw _PreviewError('未找到预览片段');
        final playlistPath = await _prepareSegmentPlaylist(
          generation,
          segment,
          work,
          httpClient,
        );
        _ensure(generation);
        await _runFFmpeg(generation, [
          '-hide_banner',
          '-loglevel',
          'error',
          '-nostdin',
          '-y',
          '-protocol_whitelist',
          'file,crypto,data',
          '-allowed_extensions',
          'ALL',
          '-extension_picky',
          '0',
          '-i',
          playlistPath,
          '-t',
          '$_clipSeconds',
          '-vf',
          _clipFilter,
          '-loop',
          '0',
          output,
        ]);
      } else {
        await _seekClip(generation, item, output, input: _source, local: false);
      }
      _ensure(generation);
      final file = File(output);
      if (!await file.exists() || await file.length() == 0) {
        throw _PreviewError('未能生成动态预览');
      }
      try {
        await File(target).delete();
      } catch (_) {}
      await file.rename(target);
      item
        ..clip = target
        ..clipState = PreviewClipState.ready;
      _notify(generation);
      await _writeManifest(directory, _duration, _slots);
      return target;
    } on _Cancelled {
      return null;
    } catch (_) {
      if (generation == _generation && !_disposed) {
        item.clipState = PreviewClipState.failed;
        _notify(generation);
      }
      return null;
    } finally {
      try {
        await work.delete(recursive: true);
      } catch (_) {}
      _releaseClipSlot();
    }
  }

  _HlsSegment? _segmentFor(_HlsPlaylist playlist, PlaybackPreview item) {
    for (final segment in playlist.segments) {
      if (segment.index == item.index) return segment;
    }
    for (final segment in playlist.segments) {
      if (item.start >= segment.start && item.start < segment.end) {
        return segment;
      }
    }
    return null;
  }

  Future<void> retry(PlaybackPreview item) async {
    if (_disposed || item.state != PreviewState.failed) return;
    _PreviewSlot? slot;
    for (final candidate in _slots) {
      if (identical(candidate.item, item)) {
        slot = candidate;
        break;
      }
    }
    if (slot == null) return;
    final generation = _generation;
    final directory = _cachePath;
    if (directory.isEmpty) return;
    item.state = PreviewState.loading;
    _busy = true;
    _notify(generation);
    try {
      await _createThumbnail(generation, slot, directory, _client);
      _ensure(generation);
      item.state = PreviewState.ready;
    } on _Cancelled {
      return;
    } catch (_) {
      if (generation != _generation) return;
      item.state = PreviewState.failed;
    }
    if (generation != _generation) return;
    _busy = false;
    _notify(generation);
    await _writeManifest(directory, _duration, _slots);
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    _cancelActive();
    super.dispose();
  }

  void _ensure(int generation) {
    if (generation != _generation || _disposed) throw const _Cancelled();
  }

  void _notify(int generation) {
    if (_disposed || generation != _generation) return;
    notifyListeners();
  }

  void _cancelActive() {
    final sessions = _ffmpegSessions.toList();
    _ffmpegSessions.clear();
    for (final session in sessions) {
      unawaited(FFmpegKit.cancel(session).catchError((Object _) {}));
    }
    _client?.close(force: true);
    _client = null;
  }

  Future<Directory> _directory(String cacheKey) async {
    final root = Directory(
      path.join((await getApplicationCacheDirectory()).path, 'previews'),
    );
    final digest =
        sha256.convert(utf8.encode(cacheKey)).toString().substring(0, 24);
    final directory = Directory(path.join(root.path, digest));
    await directory.create(recursive: true);
    return directory;
  }

  Future<
      ({
        List<PlaybackPreview> items,
        bool complete,
        Duration duration,
        int level,
        bool hasManifest,
      })> _restoreManifest(String directory) async {
    const empty = (
      items: <PlaybackPreview>[],
      complete: false,
      duration: Duration.zero,
      level: 0,
      hasManifest: false,
    );
    try {
      final manifest = File(path.join(directory, 'manifest.json'));
      if (!await manifest.exists()) return empty;
      final decoded = jsonDecode(await manifest.readAsString());
      if (decoded is! Map || decoded['version'] != _manifestVersion) {
        return empty;
      }
      final total = int.tryParse('${decoded['total']}') ?? 0;
      final durationMs = int.tryParse('${decoded['durationMs']}') ?? 0;
      final level =
          (int.tryParse('${decoded['level']}') ??
                  (decoded['dense'] == true ? 1 : 0))
              .clamp(0, _previewIntervals.length - 1);
      final items = <PlaybackPreview>[];
      for (final entry
          in (decoded['items'] as List? ?? const []).whereType<Map>()) {
        final name = entry['file'] as String? ?? '';
        if (name.isEmpty) continue;
        final full = path.join(directory, name);
        final file = File(full);
        if (!await file.exists() || await file.length() == 0) continue;
        String? clipPath;
        var clipState = PreviewClipState.none;
        final clipName = entry['clip'] as String? ?? '';
        if (clipName.isNotEmpty) {
          final clipFile = File(path.join(directory, clipName));
          if (await clipFile.exists() && await clipFile.length() > 0) {
            clipPath = clipFile.path;
            clipState = PreviewClipState.ready;
          }
        }
        items.add(
          PlaybackPreview(
            index: int.tryParse('${entry['index']}') ?? 0,
            start: Duration(
              milliseconds: int.tryParse('${entry['startMs']}') ?? 0,
            ),
            end: Duration(
              milliseconds: int.tryParse('${entry['endMs']}') ?? 0,
            ),
            state: PreviewState.ready,
            file: full,
            clip: clipPath,
            clipState: clipState,
          ),
        );
      }
      items.sort((a, b) => a.start.compareTo(b.start));
      return (
        items: items,
        complete:
            decoded['complete'] == true && total > 0 && items.length == total,
        duration: Duration(milliseconds: durationMs),
        level: level,
        hasManifest: true,
      );
    } catch (_) {
      return empty;
    }
  }

  Future<void> _writeManifest(
    String directory,
    Duration duration,
    List<_PreviewSlot> slots,
  ) async {
    final items = <Map<String, Object>>[];
    for (final slot in slots) {
      final file = slot.item.file;
      if (slot.item.state != PreviewState.ready || file == null) continue;
      final clip = slot.item.clip;
      items.add({
        'index': slot.item.index,
        'startMs': slot.item.start.inMilliseconds,
        'endMs': slot.item.end.inMilliseconds,
        'file': path.basename(file),
        if (slot.item.clipState == PreviewClipState.ready && clip != null)
          'clip': path.basename(clip),
      });
    }
    final complete = slots.isNotEmpty && items.length == slots.length;
    try {
      await File(path.join(directory, 'manifest.json')).writeAsString(
        jsonEncode({
          'version': _manifestVersion,
          'complete': complete,
          'level': _level,
          'total': slots.length,
          'durationMs': duration.inMilliseconds,
          'items': items,
        }),
        flush: true,
      );
    } catch (_) {}
  }

  bool _isHls(String source) {
    final uri = Uri.tryParse(source);
    return uri != null && uri.path.toLowerCase().endsWith('.m3u8');
  }

  Future<Duration> _localDuration() async {
    if (_fallbackDuration > 0) {
      return Duration(milliseconds: (_fallbackDuration * 1000).round());
    }
    final seconds = await _probeDuration(_source);
    return Duration(milliseconds: (seconds * 1000).round());
  }

  Future<double> _probeDuration(String input) async {
    try {
      final lower = input.toLowerCase();
      final session = await FFprobeKit.getMediaInformationFromCommandArguments([
        '-v',
        'error',
        '-hide_banner',
        '-print_format',
        'json',
        '-show_format',
        '-show_streams',
        '-protocol_whitelist',
        lower.startsWith('http')
            ? 'file,crypto,data,http,https,tcp,tls'
            : 'file,crypto,data',
        if (lower.endsWith('.m3u8')) ...[
          '-allowed_extensions',
          'ALL',
          '-extension_picky',
          '0',
        ],
        '-i',
        input,
      ]);
      final info = session.getMediaInformation()?.getAllProperties();
      final seconds =
          double.tryParse('${(info?['format'] as Map?)?['duration']}') ?? 0;
      return seconds.isFinite && seconds > 0 ? seconds : 0;
    } catch (_) {
      return 0;
    }
  }

  Duration _intervalFor(int level) =>
      _previewIntervals[level.clamp(0, _previewIntervals.length - 1)];

  List<Duration> _sampleTargets(Duration duration, {required int level}) {
    final targets = <Duration>[];
    if (duration <= Duration.zero) return targets;
    final interval = _intervalFor(level);
    for (var step = 0; step < _previewLimit; step++) {
      final target = interval * step + _previewOffset;
      if (target >= duration) break;
      targets.add(target);
    }
    if (targets.isEmpty) {
      targets.add(Duration(milliseconds: duration.inMilliseconds ~/ 2));
    }
    return targets;
  }

  List<Duration> _targets(Duration duration) =>
      _sampleTargets(duration, level: _level);

  List<_PreviewSlot> _timedSlots(Duration duration) {
    final slots = <_PreviewSlot>[];
    final interval = _intervalFor(_level);
    for (final start in _targets(duration)) {
      final end = start + interval > duration ? duration : start + interval;
      slots.add(
        _PreviewSlot(
          item: PlaybackPreview(
            index: start.inMilliseconds,
            start: start,
            end: end,
          ),
        ),
      );
    }
    return slots;
  }

  List<_PreviewSlot> _playlistSlots(_HlsPlaylist playlist) {
    final slots = <_PreviewSlot>[];
    var last = -1;
    for (final target in _targets(playlist.duration)) {
      _HlsSegment? picked;
      for (final segment in playlist.segments) {
        if (target >= segment.end) continue;
        if (target < segment.start) break;
        picked = segment;
        break;
      }
      if (picked == null) break;
      if (picked.index == last) continue;
      last = picked.index;
      slots.add(
        _PreviewSlot(
          item: PlaybackPreview(
            index: picked.index,
            start: picked.start,
            end: picked.end,
          ),
          segment: picked,
        ),
      );
    }
    return slots;
  }

  Future<void> _work(
    int generation,
    HttpClient? client,
    String directory,
    List<_PreviewSlot> slots,
  ) async {
    final pending = slots
        .where(
          (slot) =>
              slot.item.state != PreviewState.ready &&
              slot.item.state != PreviewState.failed,
        )
        .toList();
    var next = 0;
    Future<void> worker() async {
      while (true) {
        if (generation != _generation) return;
        if (next >= pending.length) return;
        final slot = pending[next++];
        slot.item.state = PreviewState.loading;
        _notify(generation);
        try {
          await _createThumbnail(generation, slot, directory, client);
          _ensure(generation);
          slot.item.state = PreviewState.ready;
        } on _Cancelled {
          return;
        } catch (_) {
          if (generation != _generation) return;
          slot.item.state = PreviewState.failed;
        }
        _notify(generation);
      }
    }

    await Future.wait([
      for (var index = 0; index < _previewConcurrency; index++) worker(),
    ]);
  }

  Future<void> _createThumbnail(
    int generation,
    _PreviewSlot slot,
    String directory,
    HttpClient? client,
  ) async {
    final work = Directory(
      path.join(
        directory,
        'work_${slot.item.index}_${slot.item.start.inMilliseconds}',
      ),
    );
    try {
      await work.create(recursive: true);
      final output = path.join(work.path, 'thumb.jpg');
      if (_local) {
        await _seekThumbnail(
          generation,
          slot,
          output,
          input: _source,
          local: true,
        );
      } else if (slot.segment case final segment?) {
        await _segmentThumbnail(
          generation,
          slot,
          segment,
          work,
          output,
          client!,
        );
      } else {
        await _seekThumbnail(
          generation,
          slot,
          output,
          input: _source,
          local: false,
        );
      }
      _ensure(generation);
      final file = File(output);
      if (!await file.exists() || await file.length() == 0) {
        throw _PreviewError('未能生成预览图');
      }
      final target = path.join(directory, slot.fileName);
      try {
        await File(target).delete();
      } catch (_) {}
      await file.rename(target);
      slot.item.file = target;
    } finally {
      try {
        await work.delete(recursive: true);
      } catch (_) {}
    }
  }

  Future<String> _prepareSegmentPlaylist(
    int generation,
    _HlsSegment segment,
    Directory work,
    HttpClient client,
  ) async {
    final range = segment.byteRange;
    final bytes = await _fetch(
      client,
      segment.uri,
      range: range == null
          ? null
          : 'bytes=${range.offset}-${range.offset + range.length - 1}',
      limit: 32 << 20,
    );
    _ensure(generation);
    final extension = _segmentExtension(segment.uri);
    final segmentName = 'segment$extension';
    await File(
      path.join(work.path, segmentName),
    ).writeAsBytes(bytes, flush: false);
    String? keyLine;
    final key = segment.key;
    if (key != null) {
      if (key.method != 'AES-128') {
        throw _PreviewError('该视频的加密方式暂不支持生成预览');
      }
      final reference = key.uri;
      if (reference == null) throw _PreviewError('视频密钥地址无效');
      final keyBytes = await _resourceBytes(
        client,
        reference,
        generation,
        1 << 20,
      );
      if (keyBytes.length != 16) throw _PreviewError('视频密钥无效');
      await File(
        path.join(work.path, 'key.bin'),
      ).writeAsBytes(keyBytes, flush: false);
      keyLine =
          '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=${key.iv ?? _sequenceIv(0)}';
    }
    String? mapLine;
    final mapUri = segment.mapUri;
    if (mapUri != null) {
      final mapBytes = await _resourceBytes(
        client,
        mapUri.toString(),
        generation,
        16 << 20,
      );
      final mapExtension = _extensionFor(mapUri, '.mp4');
      final mapName = 'init$mapExtension';
      await File(
        path.join(work.path, mapName),
      ).writeAsBytes(mapBytes, flush: false);
      mapLine = '#EXT-X-MAP:URI="$mapName"';
    }
    final seconds = segment.duration.inMicroseconds / 1000000;
    final playlist = StringBuffer()
      ..writeln('#EXTM3U')
      ..writeln('#EXT-X-VERSION:7')
      ..writeln('#EXT-X-TARGETDURATION:${seconds.ceil().clamp(1, 600)}')
      ..writeln('#EXT-X-MEDIA-SEQUENCE:0');
    if (keyLine != null) playlist.writeln(keyLine);
    if (mapLine != null) playlist.writeln(mapLine);
    playlist
      ..writeln('#EXTINF:${seconds.toStringAsFixed(3)},')
      ..writeln(segmentName)
      ..writeln('#EXT-X-ENDLIST');
    final playlistFile = File(path.join(work.path, 'index.m3u8'));
    await playlistFile.writeAsString(playlist.toString());
    return playlistFile.path;
  }

  Future<void> _segmentThumbnail(
    int generation,
    _PreviewSlot slot,
    _HlsSegment segment,
    Directory work,
    String output,
    HttpClient client,
  ) async {
    final playlistPath = await _prepareSegmentPlaylist(
      generation,
      segment,
      work,
      client,
    );
    _ensure(generation);
    await _runFFmpeg(generation, [
      '-hide_banner',
      '-loglevel',
      'error',
      '-nostdin',
      '-y',
      '-protocol_whitelist',
      'file,crypto,data',
      '-allowed_extensions',
      'ALL',
      '-extension_picky',
      '0',
      '-i',
      playlistPath,
      '-frames:v',
      '1',
      '-vf',
      'scale=$_thumbnailWidth:-2',
      '-q:v',
      '4',
      output,
    ]);
  }

  Future<void> _seekThumbnail(
    int generation,
    _PreviewSlot slot,
    String output, {
    required String input,
    required bool local,
  }) async {
    final seconds = slot.item.start.inMilliseconds / 1000;
    final lower = input.toLowerCase();
    final playlistInput = lower.endsWith('.m3u8');
    await _runFFmpeg(generation, [
      '-hide_banner',
      '-loglevel',
      'error',
      '-nostdin',
      '-y',
      '-protocol_whitelist',
      local ? 'file,crypto,data' : 'file,crypto,data,http,https,tcp,tls',
      if (playlistInput) ...[
        '-allowed_extensions',
        'ALL',
        '-extension_picky',
        '0',
      ],
      '-ss',
      seconds.toStringAsFixed(3),
      '-i',
      input,
      '-frames:v',
      '1',
      '-vf',
      'scale=$_thumbnailWidth:-2',
      '-q:v',
      '4',
      output,
    ]);
  }

  Future<void> _seekClip(
    int generation,
    PlaybackPreview item,
    String output, {
    required String input,
    required bool local,
  }) async {
    final seconds = item.start.inMilliseconds / 1000;
    final lower = input.toLowerCase();
    final playlistInput = lower.endsWith('.m3u8');
    await _runFFmpeg(generation, [
      '-hide_banner',
      '-loglevel',
      'error',
      '-nostdin',
      '-y',
      '-protocol_whitelist',
      local ? 'file,crypto,data' : 'file,crypto,data,http,https,tcp,tls',
      if (playlistInput) ...[
        '-allowed_extensions',
        'ALL',
        '-extension_picky',
        '0',
      ],
      '-ss',
      seconds.toStringAsFixed(3),
      '-t',
      '$_clipSeconds',
      '-i',
      input,
      '-vf',
      _clipFilter,
      '-loop',
      '0',
      output,
    ]);
  }

  Future<void> _runFFmpeg(int generation, List<String> arguments) async {
    _ensure(generation);
    final finished = Completer<Object?>();
    final session = await FFmpegKit.executeWithArgumentsAsync(
      arguments,
      (session) async {
        if (finished.isCompleted) return;
        try {
          final code = await session.getReturnCode();
          if (ReturnCode.isSuccess(code)) {
            finished.complete();
          } else if (ReturnCode.isCancel(code)) {
            finished.complete(const _Cancelled());
          } else {
            finished.complete(_PreviewError('预览图生成失败'));
          }
        } catch (_) {
          if (!finished.isCompleted) {
            finished.complete(_PreviewError('预览图生成失败'));
          }
        }
      },
      null,
      null,
    );
    final id = session.getSessionId();
    if (id != null) _ffmpegSessions.add(id);
    try {
      final result = await finished.future;
      if (result is _Cancelled) throw const _Cancelled();
      if (result is _PreviewError) throw result;
    } finally {
      if (id != null) _ffmpegSessions.remove(id);
    }
  }

  Future<_HlsPlaylist> _loadHls(
    int generation,
    HttpClient client,
    String source,
  ) async {
    var uri = Uri.parse(source);
    for (var depth = 0; depth < 4; depth++) {
      final bytes = await _fetch(client, uri, limit: 4 << 20);
      _ensure(generation);
      final text =
          utf8.decode(bytes, allowMalformed: true).replaceFirst('\ufeff', '');
      final variant = _selectVariant(text, uri);
      if (variant != null) {
        uri = variant;
        continue;
      }
      if (!text.trimLeft().startsWith('#EXTM3U')) {
        throw _PreviewError('暂不支持该视频格式的预览');
      }
      final playlist = _parseMedia(text, uri);
      if (!playlist.complete) throw _PreviewError('直播或未结束的视频暂不支持预览');
      if (playlist.segments.isEmpty) throw _PreviewError('播放列表中没有可用的视频片段');
      return playlist;
    }
    throw _PreviewError('播放列表嵌套层级过多');
  }

  void _checkSupported(_HlsPlaylist playlist) {
    for (final segment in playlist.segments) {
      final key = segment.key;
      if (key != null && (key.method != 'AES-128' || key.uri == null)) {
        throw _PreviewError('该视频的加密方式暂不支持生成预览');
      }
    }
  }

  Future<List<int>> _resourceBytes(
    HttpClient client,
    String reference,
    int generation,
    int limit,
  ) async {
    if (reference.startsWith('data:')) {
      final comma = reference.indexOf(',');
      if (comma < 0) throw _PreviewError('视频密钥无效');
      final header = reference.substring(0, comma);
      final payload = reference.substring(comma + 1);
      final List<int> bytes;
      try {
        bytes = header.endsWith(';base64')
            ? base64Decode(payload)
            : utf8.encode(Uri.decodeComponent(payload));
      } catch (_) {
        throw _PreviewError('视频密钥无效');
      }
      _ensure(generation);
      return bytes;
    }
    final bytes = await _fetch(client, Uri.parse(reference), limit: limit);
    _ensure(generation);
    return bytes;
  }

  Future<List<int>> _fetch(
    HttpClient client,
    Uri uri, {
    String? range,
    int limit = 4 << 20,
  }) async {
    final request = await client.getUrl(uri);
    if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      try {
        await response.drain<void>();
      } catch (_) {}
      throw _PreviewError('下载视频片段失败（${response.statusCode}）');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
      if (builder.length > limit) throw _PreviewError('视频数据过大');
    }
    return builder.takeBytes();
  }
}

Uri? _selectVariant(String text, Uri base) {
  final lines = text.replaceAll('\r\n', '\n').split('\n');
  ({int video, int rank, int height, Uri uri})? best;
  for (var index = 0; index < lines.length; index++) {
    final line = lines[index].trim();
    if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
    final attributes = _attributes(line);
    final bandwidth = int.tryParse(attributes['BANDWIDTH'] ?? '') ?? 0;
    var height = 0;
    final resolution = (attributes['RESOLUTION'] ?? '').split('x');
    if (resolution.length == 2) {
      height = int.tryParse(resolution[1]) ?? 0;
    }
    String? uriText;
    for (var next = index + 1; next < lines.length; next++) {
      final candidate = lines[next].trim();
      if (candidate.isEmpty || candidate.startsWith('#')) continue;
      uriText = candidate;
      break;
    }
    if (uriText == null) continue;
    final uri = _resolveUri(uriText, base);
    final rank =
        bandwidth > 0 ? bandwidth : (height > 0 ? height * 1000 : 1 << 50);
    final video = height > 0 ? 0 : 1;
    if (best == null ||
        video < best.video ||
        (video == best.video &&
            (rank < best.rank ||
                (rank == best.rank && height < best.height)))) {
      best = (video: video, rank: rank, height: height, uri: uri);
    }
  }
  return best?.uri;
}

_HlsPlaylist _parseMedia(String text, Uri base) {
  final lines = text.replaceAll('\r\n', '\n').split('\n');
  final segments = <_HlsSegment>[];
  final rangeEnds = <String, int>{};
  var sequence = 0;
  var complete = false;
  var offset = Duration.zero;
  double? pendingDuration;
  ({int length, int offset})? pendingRange;
  _HlsKey? currentKey;
  Uri? currentMap;
  for (final raw in lines) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
      sequence =
          int.tryParse(line.substring(line.indexOf(':') + 1).trim()) ?? 0;
      continue;
    }
    if (line.startsWith('#EXT-X-ENDLIST')) {
      complete = true;
      continue;
    }
    if (line.startsWith('#EXT-X-KEY:')) {
      final attributes = _attributes(line);
      final method = (attributes['METHOD'] ?? 'NONE').toUpperCase();
      if (method == 'NONE') {
        currentKey = null;
      } else {
        final keyFormat = attributes['KEYFORMAT'];
        if (method != 'AES-128' ||
            (keyFormat != null &&
                keyFormat.isNotEmpty &&
                keyFormat != 'identity')) {
          throw _PreviewError('该视频的加密方式暂不支持生成预览');
        }
        final uriText = attributes['URI'];
        final resolved = uriText == null
            ? null
            : uriText.startsWith('data:')
                ? uriText
                : _resolveUri(uriText, base).toString();
        final rawIv = attributes['IV'];
        currentKey = _HlsKey(
          method: method,
          uri: resolved,
          iv: rawIv == null ? null : _normalizeIv(rawIv),
        );
      }
      continue;
    }
    if (line.startsWith('#EXT-X-MAP:')) {
      final uriText = _attributes(line)['URI'];
      if (uriText != null) currentMap = _resolveUri(uriText, base);
      continue;
    }
    if (line.startsWith('#EXT-X-BYTERANGE:')) {
      final value = line.substring(line.indexOf(':') + 1).trim();
      final parts = value.split('@');
      final length = int.tryParse(parts[0].trim()) ?? 0;
      if (length > 0) {
        final start =
            parts.length > 1 ? int.tryParse(parts[1].trim()) ?? -1 : -1;
        pendingRange = (length: length, offset: start);
      }
      continue;
    }
    if (line.startsWith('#EXTINF:')) {
      final value =
          line.substring(line.indexOf(':') + 1).split(',').first.trim();
      final seconds = double.tryParse(value) ?? 0;
      pendingDuration = seconds >= 0 && seconds.isFinite ? seconds : null;
      continue;
    }
    if (line.startsWith('#')) continue;
    if (pendingDuration == null) continue;
    final uri = _resolveUri(line, base);
    final duration =
        Duration(microseconds: (pendingDuration * 1000000).round());
    final key = currentKey == null
        ? null
        : _HlsKey(
            method: currentKey.method,
            uri: currentKey.uri,
            iv: currentKey.iv ?? _sequenceIv(sequence),
          );
    ({int length, int offset})? byteRange;
    if (pendingRange != null) {
      final start = pendingRange.offset >= 0
          ? pendingRange.offset
          : (rangeEnds[uri.toString()] ?? 0);
      byteRange = (length: pendingRange.length, offset: start);
      rangeEnds[uri.toString()] = start + pendingRange.length;
    }
    segments.add(
      _HlsSegment(
        index: sequence,
        start: offset,
        end: offset + duration,
        duration: duration,
        uri: uri,
        key: key,
        mapUri: currentMap,
        byteRange: byteRange,
      ),
    );
    offset += duration;
    sequence++;
    pendingDuration = null;
    pendingRange = null;
  }
  return _HlsPlaylist(duration: offset, segments: segments, complete: complete);
}

final _attributePattern = RegExp(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)');

Map<String, String> _attributes(String line) {
  final result = <String, String>{};
  for (final match in _attributePattern.allMatches(line)) {
    final value = match.group(2)!;
    result[match.group(1)!] = value.startsWith('"') && value.endsWith('"')
        ? value.substring(1, value.length - 1)
        : value;
  }
  return result;
}

Uri _resolveUri(String reference, Uri base) {
  if (reference.startsWith('data:')) return Uri.parse(reference);
  return base.resolve(reference);
}

String _normalizeIv(String value) {
  var text = value.trim();
  if (text.startsWith('0x') || text.startsWith('0X')) {
    text = text.substring(2);
  }
  return '0x${text.toLowerCase().padLeft(32, '0')}';
}

String _sequenceIv(int sequence) =>
    '0x${sequence.toRadixString(16).padLeft(32, '0')}';

String _extensionFor(Uri uri, String fallback) {
  final extension = path.extension(uri.path).toLowerCase();
  return switch (extension) {
    '.ts' || '.mp4' || '.m4s' || '.aac' || '.m4a' || '.bin' => extension,
    _ => fallback,
  };
}

String _segmentExtension(Uri uri) => _extensionFor(uri, '.ts');
