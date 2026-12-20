import 'package:flutter/material.dart';

import '../settings_screen.dart';

List<Widget> alwaysInActions() {
  return const [
    _SettingsAction(),
  ];
}

class _SettingsAction extends StatelessWidget {
  const _SettingsAction();

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: () {
        Navigator.of(context).push(MaterialPageRoute(
          builder: (BuildContext context) => const SettingsScreen(),
        ));
      },
      icon: const Icon(Icons.settings),
    );
  }
}
