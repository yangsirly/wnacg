import 'package:flutter/material.dart';

/// The animated, fixed-size action used while a favorite request is resolving.
/// Animation is local to this subtree so the detail page does not rebuild per
/// frame, and reduced-motion users get an immediate icon swap.
class FavoriteFeedbackButton extends StatelessWidget {
  final Key buttonKey;
  final String tooltip;
  final Color backgroundColor;
  final Color foregroundColor;
  final Widget icon;
  final bool busy;
  final bool confirmed;
  final bool reduceMotion;
  final VoidCallback? onPressed;

  const FavoriteFeedbackButton({
    super.key,
    required this.buttonKey,
    required this.tooltip,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.icon,
    required this.busy,
    required this.confirmed,
    required this.reduceMotion,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final action = SizedBox(
      width: 50,
      height: 50,
      child: FloatingActionButton(
        key: buttonKey,
        heroTag: 'comic_info_favourite',
        tooltip: tooltip,
        backgroundColor: backgroundColor,
        foregroundColor: foregroundColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        onPressed: onPressed,
        child: SizedBox(
          width: 24,
          height: 24,
          child: AnimatedSwitcher(
            duration: duration,
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            layoutBuilder: (Widget? currentChild, List<Widget> _) {
              // Keep only the incoming child in the tree. The fixed 24px box
              // still gives it room to fade/scale in without exposing stale
              // accessibility keys during the short transition.
              return currentChild == null
                  ? const SizedBox.shrink()
                  : Center(child: currentChild);
            },
            transitionBuilder: (Widget child, Animation<double> animation) {
              final curved = CurveTween(curve: Curves.easeOutCubic)
                  .animate(animation);
              return FadeTransition(
                opacity: curved,
                child: ScaleTransition(
                  scale: Tween<double>(begin: 0.88, end: 1).animate(curved),
                  child: child,
                ),
              );
            },
            child: icon,
          ),
        ),
      ),
    );

    return Semantics(
      container: true,
      button: true,
      enabled: onPressed != null,
      label: tooltip,
      liveRegion: busy || confirmed,
      child: action,
    );
  }
}
