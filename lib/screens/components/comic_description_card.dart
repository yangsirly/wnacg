import 'package:flutter/material.dart';

import '../../basic/commons.dart';
import '../../configs/content_convert.dart';

/// Translucent card displaying a comic description with long-press copy
/// support and [CcText] content conversion.
class ComicDescriptionCard extends StatelessWidget {
  final String description;
  final EdgeInsetsGeometry? margin;

  const ComicDescriptionCard({
    super.key,
    required this.description,
    this.margin,
  });

  @override
  Widget build(BuildContext context) {
    final subColor = Color.alphaBlend(
      Colors.grey.shade500.withAlpha(80),
      Theme.of(context).textTheme.bodyLarge?.color ?? Colors.black,
    );
    return Container(
      margin: margin,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.grey.withAlpha(20),
        borderRadius: const BorderRadius.all(Radius.circular(6.0)),
      ),
      child: GestureDetector(
        onLongPress: () {
          confirmCopy(context, description);
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '简介',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: subColor,
              ),
            ),
            const SizedBox(height: 4),
            CcText(
              description,
              style: const TextStyle(fontSize: 13, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }
}
