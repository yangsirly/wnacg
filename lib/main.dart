import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_binding.dart'
    show initCloudSyncAtStartup, registerCloudSyncWriteHooks;
import 'package:wnacg/backend/diagnostic_log.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/screens/components/mouse_and_touch_scroll_behavior.dart';
import 'package:wnacg/lab/recommend/folder_tag_checkpoint.dart';
import 'package:window_manager/window_manager.dart';

import 'basic/commons.dart';
import 'configs/privacy_shield.dart';
import 'configs/themes.dart';
import 'screens/init_screen.dart';

bool get _isDesktopPlatform =>
    Platform.isMacOS || Platform.isWindows || Platform.isLinux;

Future<void> main() => bootstrapApp();

Future<void> bootstrapApp({
  String? storageRoot,
  bool manageDesktopWindow = true,
  Key? appKey,
}) async {
  WidgetsFlutterBinding.ensureInitialized();
  installDiagnosticErrorHandlers();
  registerFolderTagCheckpointAccountHooks();
  registerCloudSyncWriteHooks();
  Future<void> ensureStorage() => _initAppStorage(storageRoot: storageRoot);
  var storageReady = false;
  try {
    await ensureStorage();
    storageReady = true;
    await diagnosticLog.attachStorage();
  } catch (error, stack) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'wnacg startup',
        context: ErrorDescription('while initializing local storage'),
      ),
    );
  }
  if (storageReady) {
    unawaited(initCloudSyncAtStartup());
  }
  if (manageDesktopWindow && _isDesktopPlatform) {
    await _restoreDesktopWindow(loadSavedBounds: storageReady);
  }
  runApp(
    MyApp(
      key: appKey,
      manageDesktopWindow: manageDesktopWindow,
      ensureStorage: ensureStorage,
    ),
  );
}

Future<void> _initAppStorage({String? storageRoot}) async {
  // Keep legacy files in place until their format is known.
  final root =
      storageRoot ??
      (Platform.isAndroid ? await methods.androidDataLocal() : null);
  await initStorage(root: root);
}

Future<void> _restoreDesktopWindow({required bool loadSavedBounds}) async {
  try {
    await windowManager.ensureInitialized();
    var width = 600;
    var height = 900;
    var full = false;
    if (loadSavedBounds) {
      try {
        width =
            int.tryParse(await methods.loadProperty(k: 'window_width')) ?? 600;
        height =
            int.tryParse(await methods.loadProperty(k: 'window_height')) ?? 900;
        full = await methods.loadProperty(k: 'full_screen') == 'true';
      } catch (error) {
        debugPrint(
          'Failed to load desktop window bounds: ${error.runtimeType}',
        );
      }
    }
    await windowManager.waitUntilReadyToShow(
      WindowOptions(
        size: Size(
          (width <= 0 ? 600 : width).toDouble(),
          (height <= 0 ? 900 : height).toDouble(),
        ),
      ),
      () async {
        if (full) {
          await windowManager.maximize();
        }
        await windowManager.show();
        await windowManager.focus();
      },
    );
  } catch (error, stack) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'wnacg startup',
        context: ErrorDescription('while restoring desktop window'),
      ),
    );
  }
}

class MyApp extends StatefulWidget {
  final bool manageDesktopWindow;
  final Future<void> Function()? ensureStorage;
  final Widget? homeOverride;

  const MyApp({
    super.key,
    this.manageDesktopWindow = true,
    this.ensureStorage,
    this.homeOverride,
  });

  @override
  State<StatefulWidget> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp>
    with WindowListener, WidgetsBindingObserver {
  bool _appObscured = false;

  bool get _shouldManageWindow =>
      widget.manageDesktopWindow && _isDesktopPlatform;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    themeEvent.addListener(_setState);
    privacyShieldState.addListener(_setState);
    if (_shouldManageWindow) {
      windowManager.addListener(this);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    themeEvent.removeListener(_setState);
    privacyShieldState.removeListener(_setState);
    if (_shouldManageWindow) {
      windowManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final shouldObscure = switch (state) {
      AppLifecycleState.inactive ||
      AppLifecycleState.hidden ||
      AppLifecycleState.paused => true,
      AppLifecycleState.resumed => false,
      AppLifecycleState.detached => _appObscured,
    };
    if (shouldObscure != _appObscured && mounted) {
      setState(() => _appObscured = shouldObscure);
    }
  }

  void _setState() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _saveWindowProperty(String key, String value) async {
    try {
      await methods.saveProperty(k: key, v: value);
    } catch (error) {
      debugPrint(
        'Failed to persist window property $key: ${error.runtimeType}',
      );
    }
  }

  @override
  void onWindowResize() {
    if (!_shouldManageWindow) return;
    unawaited(() async {
      try {
        final size = await windowManager.getSize();
        await _saveWindowProperty(
          'window_width',
          size.width.round().toString(),
        );
        await _saveWindowProperty(
          'window_height',
          size.height.round().toString(),
        );
      } catch (error) {
        debugPrint('Failed to read desktop window size: ${error.runtimeType}');
      }
    }());
  }

  @override
  void onWindowMaximize() {
    if (!_shouldManageWindow) return;
    unawaited(_saveWindowProperty('full_screen', 'true'));
  }

  @override
  void onWindowUnmaximize() {
    if (!_shouldManageWindow) return;
    unawaited(_saveWindowProperty('full_screen', 'false'));
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      scrollBehavior: mouseAndTouchScrollBehavior,
      navigatorObservers: [routeObserver],
      themeMode: themeMode,
      theme: lightTheme,
      darkTheme: darkTheme,
      builder: (BuildContext context, Widget? child) {
        final content = child ?? const SizedBox.shrink();
        final showShield =
            _appObscured && privacyShieldState.value.backgroundBlurEnabled;
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            content,
            PrivacyShieldOverlay(
              visible: showShield,
              reduceMotion: appShouldReduceMotion(context),
            ),
          ],
        );
      },
      home:
          widget.homeOverride ??
          InitScreen(ensureStorage: widget.ensureStorage),
    );
  }
}
