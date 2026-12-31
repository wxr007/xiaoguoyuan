import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../drama_feed.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import 'drama_tile.dart';
import 'focus_ring.dart';
import 'motion/motion_widgets.dart';

(int, double, double) _gridLayout(
  BuildContext context,
  double width, {
  bool landscape = false,
}) {
  final form = AppScope.formFactorOf(context);
  final (base, spacing, runSpacing) = switch (form) {
    FormFactor.phone => (3, 10.0, 22.0),
    FormFactor.television => (
      ((width + 20) / 120).floor().clamp(3, 8),
      20.0,
      24.0,
    ),
    FormFactor.window => (
      math.max(2, ((width + 18) / 178).floor()),
      18.0,
      24.0,
    ),
    FormFactor.pad => ((width / 180).floor().clamp(4, 9), 18.0, 22.0),
  };
  if (!landscape) return (base, spacing, runSpacing);
  if (form == FormFactor.television) return (4, spacing, runSpacing);
  return (math.max(1, base - 1), spacing, runSpacing);
}

bool _landscapeGrid(BuildContext context) {
  final repository = AppScope.of(context).repository;
  return repository.landscapeCover(repository.currentSource);
}

double dramaTileWidth(BuildContext context, double width) {
  final landscape = _landscapeGrid(context);
  final (columns, spacing, _) = _gridLayout(
    context,
    width,
    landscape: landscape,
  );
  return (width - (columns - 1) * spacing) / columns;
}

SliverGridDelegate dramaGridDelegate(
  BuildContext context,
  double width, {
  bool? landscape,
}) {
  final horizontal = landscape ?? _landscapeGrid(context);
  final (columns, spacing, runSpacing) = _gridLayout(
    context,
    width,
    landscape: horizontal,
  );
  final tile = (width - (columns - 1) * spacing) / columns;
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    crossAxisSpacing: spacing,
    mainAxisSpacing: runSpacing,
    mainAxisExtent: DramaTile.extentFor(
      context,
      tile,
      landscape: horizontal,
    ),
  );
}

KeyEventResult wrapGridRow(int index, int columns, int count, KeyEvent event) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final primary = FocusManager.instance.primaryFocus;
  final last = count - 1;
  switch (event.logicalKey) {
    case LogicalKeyboardKey.arrowRight
        when index % columns == columns - 1 || index == last:
      if (index < last) primary?.nextFocus();
      return KeyEventResult.handled;
    case LogicalKeyboardKey.arrowLeft when index % columns == 0 && index > 0:
      primary?.previousFocus();
      return KeyEventResult.handled;
    default:
      return KeyEventResult.ignored;
  }
}

class DramaSliverGrid extends StatelessWidget {
  const DramaSliverGrid({
    super.key,
    required this.width,
    required this.items,
    required this.onOpen,
    this.onMore,
    this.rankOf,
    this.autofocus = false,
    this.entered,
    this.showScore = false,
    this.exploreBlur = false,
    this.allowLandscape = true,
    this.downloadedOf,
  });
  final bool exploreBlur;
  final bool allowLandscape;
  final double width;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<Drama>? onMore;
  final int? Function(Drama drama)? rankOf;
  final int Function(Drama drama)? downloadedOf;
  final bool autofocus;
  final Set<Object>? entered;
  final bool showScore;

  @override
  Widget build(BuildContext context) {
    final horizontal = allowLandscape && _landscapeGrid(context);
    final (columns, _, _) = _gridLayout(
      context,
      width,
      landscape: horizontal,
    );
    return SliverGrid.builder(
      gridDelegate: dramaGridDelegate(
        context,
        width,
        landscape: horizontal,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final drama = items[index];
        final tile = Focus(
          key: ValueKey(drama.id),
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) =>
              wrapGridRow(index, columns, items.length, event),
          child: DramaTile(
            drama: drama,
            landscape: allowLandscape ? null : false,
            rank: rankOf?.call(drama),
            downloaded: downloadedOf?.call(drama) ?? 0,
            autofocus: autofocus && index == 0,
            showScore: showScore,
            exploreBlur: exploreBlur,
            onTap: () => onOpen(drama),
            onMore: onMore == null ? null : () => onMore!(drama),
          ),
        );
        final played = entered;
        if (played == null) return tile;
        return EnterOnce(
          key: ValueKey(drama.id),
          id: drama.id,
          played: played,
          index: index,
          child: tile,
        );
      },
    );
  }
}

class AutoLoadMore extends StatefulWidget {
  const AutoLoadMore({super.key, required this.feed, required this.child});
  final DramaFeed feed;
  final Widget child;

  @override
  State<AutoLoadMore> createState() => _AutoLoadMoreState();
}

class _AutoLoadMoreState extends State<AutoLoadMore> {
  BuildContext? _scrollable;

  @override
  void initState() {
    super.initState();
    widget.feed.addListener(_feedChanged);
  }

  @override
  void didUpdateWidget(covariant AutoLoadMore oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed == widget.feed) return;
    oldWidget.feed.removeListener(_feedChanged);
    widget.feed.addListener(_feedChanged);
  }

  @override
  void dispose() {
    widget.feed.removeListener(_feedChanged);
    super.dispose();
  }

  void _feedChanged() {
    if (widget.feed.paged || !widget.feed.canLoadMore) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final scrollable = _scrollable;
      if (!mounted || scrollable == null || !scrollable.mounted) return;
      final state = scrollable.findAncestorStateOfType<ScrollableState>();
      if (state?.position case final position?
          when position.hasContentDimensions) {
        _check(position, 0, scrollable);
      }
    });
  }

  bool _check(ScrollMetrics metrics, int depth, BuildContext? context) {
    if (widget.feed.paged || depth != 0 || metrics.axis != Axis.vertical) {
      return false;
    }
    _scrollable = context;
    final feed = widget.feed;
    if (metrics.extentAfter < 600 && feed.canLoadMore) {
      WidgetsBinding.instance.addPostFrameCallback((_) => feed.loadMore());
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) => _check(
          notification.metrics,
          notification.depth,
          notification.context,
        ),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (notification) => _check(
            notification.metrics,
            notification.depth,
            notification.context,
          ),
          child: widget.child,
        ),
      );
}

class FeedFooter extends StatelessWidget {
  const FeedFooter({super.key, required this.feed});
  final DramaFeed feed;

  @override
  Widget build(BuildContext context) {
    if (feed.paged) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return SizedBox(
      height: 72,
      child: FadeSwitcher(
        duration: Motion.short,
        child: KeyedSubtree(
          key: ValueKey(
            feed.loadingMore
                ? 0
                : feed.error.isNotEmpty
                ? 1
                : feed.hasMore
                ? 2
                : 3,
          ),
          child: Center(
            child: feed.loadingMore
                ? const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  )
                : feed.error.isNotEmpty
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          feed.error,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: caption,
                        ),
                      ),
                      const SizedBox(width: 8),
                      FocusRing(
                        radius: 999,
                        child: TextButton(
                          onPressed: feed.hasMore
                              ? feed.loadMore
                              : () => feed.reload(force: true),
                          child: const Text('重试'),
                        ),
                      ),
                    ],
                  )
                : feed.hasMore
                ? null
                : Text('已经到底了', style: caption),
          ),
        ),
      ),
    );
  }
}

class FeedPager extends StatelessWidget {
  const FeedPager({
    super.key,
    required this.feed,
    this.controller,
    this.inset = 16,
  });
  final DramaFeed feed;
  final ScrollController? controller;
  final double inset;

  Future<void> _go(Future<void> Function() move) async {
    final before = feed.pageNumber;
    await move();
    if (feed.pageNumber == before) return;
    final scroll = controller;
    if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: feed,
    builder: (context, _) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final caption = theme.textTheme.bodySmall?.copyWith(
        color: colors.onSurfaceVariant,
      );
      final Widget status;
      if (feed.loadingMore) {
        status = const SizedBox.square(
          dimension: 18,
          child: CircularProgressIndicator(strokeWidth: 2.5),
        );
      } else if (feed.error.isNotEmpty) {
        status = Tooltip(
          message: feed.error,
          child: Text(
            feed.error,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: caption?.copyWith(color: colors.error),
          ),
        );
      } else {
        status = Text(
          '第 ${feed.pageNumber} 页',
          style: theme.textTheme.titleSmall,
        );
      }
      return Material(
        color: colors.surface,
        child: SafeArea(
          top: false,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: colors.outlineVariant.withValues(alpha: .5),
                ),
              ),
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(inset, 8, inset, 8),
              child: Row(
                children: [
                  FocusRing(
                    radius: 999,
                    child: TextButton.icon(
                      onPressed: feed.canPreviousPage
                          ? () => unawaited(_go(feed.previousPage))
                          : null,
                      icon: const Icon(Icons.chevron_left_rounded, size: 18),
                      label: const Text('上一页'),
                    ),
                  ),
                  Expanded(child: Center(child: status)),
                  FocusRing(
                    radius: 999,
                    child: TextButton.icon(
                      onPressed: feed.canNextPage
                          ? () => unawaited(_go(feed.nextPage))
                          : null,
                      icon: const Icon(Icons.chevron_right_rounded, size: 18),
                      label: Text(feed.error.isNotEmpty ? '重试' : '下一页'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class DramaGridSkeleton extends StatefulWidget {
  const DramaGridSkeleton({super.key, required this.padding});
  final EdgeInsets padding;

  @override
  State<DramaGridSkeleton> createState() => _DramaGridSkeletonState();
}

class _DramaGridSkeletonState extends State<DramaGridSkeleton>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  late final _opacity = Tween(
    begin: .45,
    end: 1.0,
  ).animate(CurvedAnimation(parent: _pulse, curve: Motion.standard));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _pulse
        ..stop()
        ..value = 1;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: '正在加载',
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final padding = widget.padding;
          final width = constraints.maxWidth - padding.horizontal;
          final landscape = _landscapeGrid(context);
          final (columns, _, runSpacing) = _gridLayout(
            context,
            width,
            landscape: landscape,
          );
          final extent = DramaTile.extentFor(
            context,
            dramaTileWidth(context, width),
            landscape: landscape,
          );
          final rows = constraints.hasBoundedHeight
              ? ((constraints.maxHeight - padding.vertical) /
                        (extent + runSpacing))
                    .ceil()
                    .clamp(1, 12)
              : 4;
          final fill = Theme.of(context).colorScheme.surfaceContainerHighest;
          return FadeTransition(
            opacity: _opacity,
            child: GridView.builder(
              primary: false,
              physics: const NeverScrollableScrollPhysics(),
              padding: padding,
              gridDelegate: dramaGridDelegate(context, width),
              itemCount: rows * columns,
              itemBuilder: (context, _) => _SkeletonTile(fill: fill),
            ),
          );
        },
      ),
    ),
  );
}

class _SkeletonTile extends StatelessWidget {
  const _SkeletonTile({required this.fill});
  final Color fill;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final title = scaler.scale(DramaTile.titleStyle(context).fontSize!) * 1.3;
    final subtitle =
        scaler.scale(DramaTile.subtitleStyle(context).fontSize!) * 1.3;
    Widget bar(double height, double width) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SizedBox(
        height: height,
        child: FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: width,
          heightFactor: .7,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: 2 / 3,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        const SizedBox(height: 9),
        bar(title, .9),
        bar(title, .6),
        const SizedBox(height: 4),
        bar(subtitle, .4),
      ],
    );
  }
}
