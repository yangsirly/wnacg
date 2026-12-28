import 'dart:async';
import '../backend/cloud_sync/cloud_sync_binding.dart'
    show reloadCloudSyncAfterLoginCheck;
import '../backend/download_storage.dart' show initDownloadStorageLocation;
import '../backend/downloads.dart' show resumeDownloads;
import 'package:flutter/material.dart';
import 'package:wnacg/configs/doh.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/numeric_search_source.dart';

import '../configs/android_version.dart';
import '../configs/auto_backup.dart';
import '../configs/auto_clean.dart';
import '../configs/config_reload.dart';
import '../configs/download_foreground_notice.dart';
import '../configs/download_thread_count.dart';
import '../configs/feed_network.dart';
import '../configs/comic_reader_override.dart';
import '../configs/login_state.dart';
import '../configs/versions.dart';
import '../configs/view_log_clean.dart';
import '../lab/discover/discover_access.dart';
import '../lab/discover/feed_exclusions.dart';
import 'app_screen.dart';

class InitScreen extends StatefulWidget {
  final Future<void> Function()? ensureStorage;

  const InitScreen({super.key, this.ensureStorage});

  @override
  State<StatefulWidget> createState() => _InitScreenState();
}

class _InitScreenState extends State<InitScreen> {
  bool _failed = false;
  bool _initializing = false;

  Future<void> _init() async {
    await widget.ensureStorage?.call();
    await initAndroidVersion();
    await initVersion();
    await initRestorablePreferenceConfigs();
    await initComicReaderOverrides();
    await initNumericSearchSource();
    await initHost();
    await initDoh();
    await initDownloadThreadCount();
    await initDownloadForegroundNotice();
    await _runStartupCleanup(
      'download storage location',
      initDownloadStorageLocation,
    );
    // Restore local opt-in before AppScreen can start any feed capture.
    // Cached, error-tolerant KV read only; never starts network activity.
    await loadDiscoverEnabled();
    await loadDiscoverFeedExclusionsEnabled();
    await _runStartupCleanup('cache cleanup config', initAutoCleanConfig);
    await _runStartupCleanup('auto backup config', initAutoBackupConfig);
    await _runStartupCleanup('history cleanup', initViewLogClean);
    if (!mounted) return;
    unawaited(
      Future<void>.sync(() async {
        await initLogin();
        await reloadCloudSyncAfterLoginCheck();
      }).catchError((Object error) {
        debugPrint('Login check failed: ${error.runtimeType}');
      }),
    );
    unawaited(
      Future<void>.sync(() async {
        await feedNetwork.ensureInitialized();
        await resumeDownloads();
      }).catchError((Object error) {
        debugPrint('Download recovery failed: ${error.runtimeType}');
      }),
    );
    Navigator.of(
      context,
    ).pushReplacement(MaterialPageRoute(builder: (_) => const AppScreen()));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(
        Future<void>.sync(() async {
          await runStartupAutoCleanIfDue();
        }).catchError((Object error) {
          debugPrint('Startup cache cleanup failed: ${error.runtimeType}');
        }),
      );
      unawaited(
        Future<void>.sync(() async {
          await runStartupAutoBackupIfDue();
        }).catchError((Object error) {
          debugPrint('Startup auto backup failed: ${error.runtimeType}');
        }),
      );
    });
  }

  Future<void> _runStartupCleanup(
    String label,
    Future<dynamic> Function() task,
  ) async {
    try {
      await task();
    } on StateError {
      rethrow;
    } catch (error) {
      debugPrint('Startup $label failed: ${error.runtimeType}');
    }
  }

  Future<void> _start() async {
    if (_initializing) return;
    _initializing = true;
    try {
      await _init();
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'wnacg startup',
          context: ErrorDescription('while loading local settings'),
        ),
      );
      if (mounted) {
        setState(() => _failed = true);
      }
    } finally {
      _initializing = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: _failed
            ? TextButton(
                onPressed: () {
                  if (_initializing) return;
                  setState(() => _failed = false);
                  _start();
                },
                child: const Text('本地设置加载失败，点击重试'),
              )
            : const CircularProgressIndicator(),
      ),
    );
  }
}
