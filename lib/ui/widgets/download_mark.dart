import 'package:flutter/material.dart';

class DownloadMark extends StatelessWidget {
  const DownloadMark({
    super.key,
    required this.count,
    required this.total,
    this.size = 22,
  });
  final int count;
  final int total;
  final double size;

  static String labelFor(int count, int total) {
    if (total > 0 && count >= total) return '已下载';
    return total > 0 ? '已下载 $count/$total 集' : '已下载 $count 集';
  }

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final all = total > 0 && count >= total;
    return Semantics(
      label: labelFor(count, total),
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colors.primary,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.28),
              blurRadius: 4,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        child: Icon(
          all ? Icons.download_done_rounded : Icons.download_rounded,
          size: size * 0.62,
          color: colors.onPrimary,
        ),
      ),
    );
  }
}
