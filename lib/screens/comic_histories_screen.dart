import 'package:flutter/material.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';

/// Unified reading history route backed by [ShelfScreen] in history-only mode.
class ComicHistoriesScreen extends StatelessWidget {
  const ComicHistoriesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const ShelfScreen(historyOnly: true);
  }
}
