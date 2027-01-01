import 'package:flutter/material.dart';

class ContentLoading extends StatelessWidget {
  final String label;

  const ContentLoading({super.key, this.label = "加载中"});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final hasBoundedWidth =
            constraints.hasBoundedWidth && constraints.maxWidth.isFinite;
        final hasBoundedHeight =
            constraints.hasBoundedHeight && constraints.maxHeight.isFinite;
        final width = hasBoundedWidth ? constraints.maxWidth : 120.0;
        final height = hasBoundedHeight ? constraints.maxHeight : 120.0;
        final rawMin = width < height ? width : height;
        final min = rawMin.isFinite && rawMin > 0 ? rawMin : 120.0;
        final indicatorSize = (min / 2).clamp(24.0, 36.0).toDouble();
        final strokeWidth = (indicatorSize / 10).clamp(2.4, 3.2).toDouble();
        final gap = (min / 10).clamp(8.0, 16.0).toDouble();
        final fontSize = (min / 15).clamp(12.0, 16.0).toDouble();
        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;
        final content = Column(
          mainAxisSize: hasBoundedHeight ? MainAxisSize.max : MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (hasBoundedHeight) const Spacer(),
            SizedBox(
              width: indicatorSize,
              height: indicatorSize,
              child: CircularProgressIndicator(
                strokeWidth: strokeWidth,
                color: colorScheme.secondary,
                backgroundColor: colorScheme.onSurface.withValues(alpha: 0.14),
              ),
            ),
            SizedBox(height: gap),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                label,
                textAlign: TextAlign.center,
                softWrap: true,
                style: (theme.textTheme.bodyMedium ?? const TextStyle())
                    .copyWith(
                      fontSize: fontSize,
                      color: colorScheme.onSurfaceVariant,
                    ),
              ),
            ),
            if (hasBoundedHeight) const Spacer(),
          ],
        );
        return Center(child: content);
      },
    );
  }
}
