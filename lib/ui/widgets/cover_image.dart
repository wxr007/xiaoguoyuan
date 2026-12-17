import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../core_bridge.dart';
import '../../cover_loader.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import 'motion/motion_widgets.dart';

const vipGold = Color(0xFFF6C86B);
const onVipGold = Color(0xFF40300D);

class VipBadge extends StatelessWidget {
  const VipBadge({super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(
      color: vipGold,
      borderRadius: BorderRadius.circular(6),
    ),
    child: const Text(
      'VIP',
      style: TextStyle(
        color: onVipGold,
        fontSize: 11,
        fontWeight: FontWeight.w800,
        height: 1.2,
      ),
    ),
  );
}

int coverDecodeWidth(BuildContext context, double width) {
  final pixels =
      (width * MediaQuery.devicePixelRatioOf(context) / 80).ceil() * 80;
  return pixels < 440 ? 440 : (pixels > 1440 ? 1440 : pixels);
}

final _coverRatios = <String, double>{};
final _coverAspectTasks = <String, Future<double?>>{};
final _coverAspectFailed = <String>{};

Future<double?> coverAspect(String path) {
  final cached = _coverRatios[path];
  if (cached != null) return Future.value(cached);
  if (_coverAspectFailed.contains(path)) return Future<double?>.value();
  return _coverAspectTasks[path] ??= _readCoverAspect(path);
}

Future<double?> _readCoverAspect(String path) async {
  try {
    final buffer = await ImmutableBuffer.fromUint8List(
      await File(path).readAsBytes(),
    );
    final descriptor = await ImageDescriptor.encoded(buffer);
    try {
      final ratio = descriptor.width / descriptor.height;
      if (!ratio.isFinite || ratio <= 0) {
        _coverAspectFailed.add(path);
        return null;
      }
      _coverRatios[path] = ratio;
      return ratio;
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  } catch (_) {
    _coverAspectFailed.add(path);
    return null;
  } finally {
    _coverAspectTasks.remove(path);
  }
}

class CoverAspect extends StatefulWidget {
  const CoverAspect({
    super.key,
    required this.drama,
    required this.builder,
    this.fallback = 2 / 3,
  });
  final Drama drama;
  final Widget Function(BuildContext context, double ratio) builder;
  final double fallback;

  @override
  State<CoverAspect> createState() => _CoverAspectState();
}

class _CoverAspectState extends State<CoverAspect> {
  double? _ratio;
  String _key = '';
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load();
  }

  @override
  void didUpdateWidget(covariant CoverAspect oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.drama.id != widget.drama.id ||
        oldWidget.drama.cover != widget.drama.cover) {
      _load();
    }
  }

  Future<void> _load() async {
    final drama = widget.drama;
    final key = '${drama.id}\u0000${drama.cover}';
    _key = key;
    final repository = AppScope.of(context).repository;
    var path = repository.knownCover(drama);
    if (path == null) {
      try {
        path = await repository.cover(drama);
      } catch (_) {
        return;
      }
    } else if (_coverRatios[path] case final cached?) {
      _ratio = cached;
      return;
    }
    final ratio = await coverAspect(path);
    if (!mounted || _key != key || ratio == null || ratio == _ratio) return;
    setState(() => _ratio = ratio);
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _ratio ?? widget.fallback);
}

class DramaCover extends StatelessWidget {
  const DramaCover({
    super.key,
    required this.drama,
    this.radius = 12,
    this.details = true,
    this.rank,
    this.showScore = false,
    this.exploreBlur = false,
    this.decodeWidth,
  });
  final Drama drama;
  final double radius;
  final bool details;
  final bool exploreBlur;
  final bool showScore;
  final int? rank;
  final int? decodeWidth;
  static const imagesDisabled = bool.fromEnvironment('DISABLE_REMOTE_IMAGES');

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.movie_creation_outlined,
          size: 36,
          color: colors.onSurfaceVariant,
        ),
      ),
    );
    Widget image = Stack(
      fit: StackFit.expand,
      children: [
        placeholder,
        if (!imagesDisabled && drama.id.isNotEmpty)
          CoverImage(
            key: ValueKey(drama.id),
            drama: drama,
            repository: AppScope.of(context).repository,
            placeholder: placeholder,
            decodeWidth: decodeWidth,
          ),
      ],
    );
    final blurred =
        CoverBlurScope.of(context)?.blurs(drama, explore: exploreBlur) ?? false;
    image = ImageFiltered(
      enabled: blurred,
      imageFilter: ImageFilter.blur(
        sigmaX: 16,
        sigmaY: 16,
        tileMode: TileMode.clamp,
      ),
      child: image,
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          image,
          if (details)
            const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.center,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Color(0xC7000000)],
                  ),
                ),
              ),
            ),
          if (details && (drama.badge.isNotEmpty || drama.episodes > 0))
            Positioned(
              left: 9,
              right: 9,
              bottom: 9,
              child: Text(
                drama.badge.isNotEmpty ? drama.badge : '共 ${drama.episodes} 集',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  height: 1.3,
                ),
              ),
            ),
          if (details && showScore && drama.score.isNotEmpty)
            Positioned(
              right: 9,
              bottom: 9,
              child: Text(
                drama.score,
                style: const TextStyle(
                  color: Color(0xFFFFC542),
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          if (details && drama.vip)
            Positioned(
              left: rank == null ? 8 : null,
              right: rank == null ? null : 8,
              top: 8,
              child: const VipBadge(),
            ),
          if (details && drama.sourceName.isNotEmpty && !drama.vip && rank == null)
            Positioned(
              left: 8,
              top: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0x99000000),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  drama.sourceName,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    height: 1.2,
                  ),
                ),
              ),
            ),
          if (rank case final rank?)
            Positioned(left: 0, top: 0, child: RankBadge(rank: rank)),
        ],
      ),
    );
  }
}

class RankBadge extends StatelessWidget {
  const RankBadge({super.key, required this.rank});
  final int rank;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final top = rank <= 3;
    return Container(
      constraints: const BoxConstraints(minWidth: 28),
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: !top
            ? const Color(0x8C000000)
            : theme.brightness == Brightness.dark
            ? theme.colorScheme.inversePrimary
            : theme.colorScheme.primary,
        borderRadius: const BorderRadius.only(bottomRight: Radius.circular(10)),
      ),
      child: Text(
        '$rank',
        style: TextStyle(
          color: Colors.white,
          fontSize: top ? 15 : 13,
          fontWeight: FontWeight.w800,
          height: 1,
        ),
      ),
    );
  }
}

class CoverImage extends StatefulWidget {
  const CoverImage({
    super.key,
    required this.drama,
    required this.repository,
    required this.placeholder,
    this.retryable = true,
    this.decodeWidth,
  });
  final Drama drama;
  final AppRepository repository;
  final Widget placeholder;
  final bool retryable;
  final int? decodeWidth;

  @override
  State<CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<CoverImage> {
  static const _decodeWidth = 440;
  CoverRequest? _request;
  Future<String>? _file;
  String? _known;
  String? _shown;
  int _revision = 0;
  bool _failed = false;
  bool _retryOnFailure = false;
  bool _retryQueued = false;
  String? _failedPath;

  @override
  void initState() {
    super.initState();
    _revision = widget.repository.catalogUpdates.coverRevision(widget.drama.id);
    widget.repository.catalogUpdates.addListener(_metadataChanged);
    _load();
  }

  @override
  void didUpdateWidget(covariant CoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) {
      oldWidget.repository.catalogUpdates.removeListener(_metadataChanged);
      widget.repository.catalogUpdates.addListener(_metadataChanged);
    }
    if (oldWidget.repository != widget.repository ||
        oldWidget.drama.source != widget.drama.source) {
      _failed = _retryOnFailure = false;
      _failedPath = null;
      _shown = null;
      _revision = widget.repository.catalogUpdates.coverRevision(
        widget.drama.id,
      );
      _load();
    } else if (oldWidget.drama.cover != widget.drama.cover) {
      _load();
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    widget.repository.catalogUpdates.removeListener(_metadataChanged);
    super.dispose();
  }

  void _load() {
    _request?.cancel();
    _request = null;
    _known = widget.repository.knownCover(widget.drama);
    _file = CoverLoader.cached(widget.repository, widget.drama);
    if (_file != null) return;
    final request = _request = CoverLoader.request(
      widget.repository,
      widget.drama,
    );
    _file = request.file;
  }

  void _metadataChanged() {
    final revision = widget.repository.catalogUpdates.coverRevision(
      widget.drama.id,
    );
    if (revision == _revision) return;
    _revision = revision;
    _retryOnFailure = true;
    if (_failed) _queueRetry();
  }

  void _queueRetry() {
    if (_retryQueued || !_retryOnFailure) return;
    _retryQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _retryQueued = false;
      if (!mounted || !_retryOnFailure) return;
      _retryOnFailure = false;
      _retry(_failedPath);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  int get _targetWidth => widget.decodeWidth ?? _decodeWidth;

  Future<void> _retry(String? path) async {
    if (path != null) {
      await ResizeImage.resizeIfNeeded(
        _targetWidth,
        null,
        FileImage(File(path)),
      ).evict();
    }
    if (!mounted) return;
    _request?.cancel();
    setState(() {
      _request = null;
      _known = null;
      _failed = _retryOnFailure = false;
      _failedPath = null;
      _file = widget.repository.cover(
        widget.repository.catalogUpdates.current(widget.drama),
        force: true,
      );
    });
  }

  Widget _failure(String? path) {
    _failed = true;
    _failedPath = path;
    if (_retryOnFailure) _queueRetry();
    if (!widget.retryable) return widget.placeholder;
    return Center(
      child: IconButton(
        tooltip: '重试海报',
        onPressed: () => _retry(path),
        icon: Icon(
          Icons.refresh_rounded,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: _file,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        final known = _known ?? _shown;
        return known == null ? widget.placeholder : _image(known);
      }
      if (snapshot.hasError || !snapshot.hasData) return _failure(null);
      return _image(snapshot.data!);
    },
  );

  Widget _image(String path) {
    _shown = path;
    unawaited(coverAspect(path));
    return Image.file(
      File(path),
      fit: BoxFit.cover,
      cacheWidth: _targetWidth,
      excludeFromSemantics: true,
      frameBuilder: fadeInFrameBuilder,
      errorBuilder: (_, _, _) => _failure(path),
    );
  }
}
