import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/basic/entities.dart';

import 'later_controller.dart';
import 'shelf_models.dart';

/// Compact [IconButton] for toggling "稍后再看" from detail or hub entry points.
///
/// Shares [labShelfLaterController]'s lazy in-memory cache so mounting does not
/// issue per-card database queries, and tapping toggles state with undo + error
/// feedback without touching reading history or network.
class LaterButton extends StatefulWidget {
  final ComicSimple comic;
  final ShelfLaterController? controller;
  final ShelfLaterController? _controllerForTest;

  const LaterButton({
    super.key,
    required this.comic,
    this.controller,
    @visibleForTesting ShelfLaterController? controllerForTest,
  }) : _controllerForTest = controllerForTest;

  @override
  State<LaterButton> createState() => _LaterButtonState();
}

class _LaterButtonState extends State<LaterButton> {
  ShelfLaterController get _controller =>
      widget.controller ?? widget._controllerForTest ?? labShelfLaterController;

  @override
  void initState() {
    super.initState();
    unawaited(_controller.ensureLoaded().catchError((_) => const <int, ShelfMarker>{}));
  }

  @override
  void didUpdateWidget(covariant LaterButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.controller, oldWidget.controller) ||
        !identical(widget._controllerForTest, oldWidget._controllerForTest)) {
      unawaited(
        _controller.ensureLoaded().catchError((_) => const <int, ShelfMarker>{}),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return ValueListenableBuilder<Map<int, ShelfMarker>>(
      valueListenable: _controller.markersListenable,
      builder: (context, markers, _) {
        final isLater = markers[widget.comic.id]?.readLater == true;
        return IconButton(
          tooltip: isLater ? '移出稍后再看' : '加入稍后再看',
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          padding: const EdgeInsets.all(6),
          icon: Icon(
            isLater ? Icons.bookmark : Icons.bookmark_border,
            size: 20,
            color: isLater ? primary : null,
          ),
          onPressed: () {
            unawaited(
              toggleLaterWithFeedback(
                context,
                widget.comic,
                controller: _controller,
              ),
            );
          },
        );
      },
    );
  }
}
