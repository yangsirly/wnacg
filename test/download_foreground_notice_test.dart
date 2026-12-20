import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wnacg/backend/downloads.dart' show downloadBusy;
import 'package:wnacg/configs/download_foreground_notice.dart';

class _FakePlatform {
  _FakePlatform({
    this.androidVersion = 34,
    this.granted = false,
    this.requestResult = PermissionStatus.denied,
    Map<String, String>? stored,
  }) : stored = stored ?? {};

  int androidVersion;
  bool granted;
  PermissionStatus requestResult;
  final Map<String, String> stored;
  final saves = <String, String>{};
  final notices = <bool>[];
  int statusChecks = 0;
  int requests = 0;

  DownloadForegroundNoticeHooks hooks() => DownloadForegroundNoticeHooks(
        isAndroid: () => true,
        getAndroidVersion: () => androidVersion,
        loadProperty: (k) async => stored[k] ?? '',
        saveProperty: (k, v) async {
          saves[k] = v;
          stored[k] = v;
        },
        isNotificationGranted: () async {
          statusChecks++;
          return granted;
        },
        requestNotification: () async {
          requests++;
          if (requestResult.isGranted) granted = true;
          return requestResult;
        },
        setNotice: (on) async => notices.add(on),
      );
}

Future<void> _settle() async {
  await Future<void>.delayed(Duration.zero);
  await waitForDownloadForegroundNoticeForTest();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    resetDownloadForegroundNoticeForTest();
    downloadBusy.value = false;
  });

  test('startup restore without permission never prompts or rewrites config',
      () async {
    final fake = _FakePlatform();
    resetDownloadForegroundNoticeForTest(hooks: fake.hooks());
    downloadBusy.value = true;
    await initDownloadForegroundNotice();
    await _settle();

    expect(fake.statusChecks, greaterThan(0));
    expect(fake.requests, 0);
    expect(fake.saves, isEmpty);
    expect(fake.notices, isEmpty);
    expect(downloadForegroundNotice, isTrue);
  });

  test('busy changes later still never prompt; system grant is honoured',
      () async {
    final fake = _FakePlatform();
    resetDownloadForegroundNoticeForTest(hooks: fake.hooks());
    await initDownloadForegroundNotice();
    downloadBusy.value = true;
    await _settle();
    downloadBusy.value = false;
    await _settle();
    expect(fake.requests, 0);
    expect(fake.notices, isEmpty);

    // User allows notifications in system settings; next download shows it.
    fake.granted = true;
    downloadBusy.value = true;
    await _settle();
    downloadBusy.value = false;
    await _settle();
    expect(fake.requests, 0);
    expect(fake.saves, isEmpty);
    expect(fake.notices, [true, false]);
  });

  test('android below 13 needs no runtime permission', () async {
    final fake = _FakePlatform(androidVersion: 32);
    resetDownloadForegroundNoticeForTest(hooks: fake.hooks());
    await initDownloadForegroundNotice();
    downloadBusy.value = true;
    await _settle();
    expect(fake.statusChecks, 0);
    expect(fake.requests, 0);
    expect(fake.notices, [true]);
  });

  test('stored off stays off and is not prompted', () async {
    final fake = _FakePlatform(
      granted: true,
      stored: {'downloadForegroundNotice': 'false'},
    );
    resetDownloadForegroundNoticeForTest(hooks: fake.hooks());
    await initDownloadForegroundNotice();
    downloadBusy.value = true;
    await _settle();
    expect(downloadForegroundNotice, isFalse);
    expect(fake.requests, 0);
    expect(fake.notices, isEmpty);
  });

  test('user refusal keeps previous choice and allows explicit retry',
      () async {
    final fake = _FakePlatform(stored: {'downloadForegroundNotice': 'false'});
    resetDownloadForegroundNoticeForTest(hooks: fake.hooks());
    await initDownloadForegroundNotice();

    expect(await setDownloadForegroundNoticeForTest(true), isNotNull);
    expect(fake.requests, 1);
    expect(fake.saves, isEmpty);
    expect(downloadForegroundNotice, isFalse);

    fake.requestResult = PermissionStatus.permanentlyDenied;
    expect(await setDownloadForegroundNoticeForTest(true), contains('系统设置'));
    expect(fake.requests, 2);
    expect(fake.saves, isEmpty);

    fake.requestResult = PermissionStatus.granted;
    downloadBusy.value = true;
    expect(await setDownloadForegroundNoticeForTest(true), isNull);
    await _settle();
    expect(fake.requests, 3);
    expect(fake.saves, {'downloadForegroundNotice': 'true'});
    expect(downloadForegroundNotice, isTrue);
    expect(fake.notices, [true]);
  });

  test('turning off saves choice and stops an active notice', () async {
    final fake = _FakePlatform(granted: true);
    resetDownloadForegroundNoticeForTest(hooks: fake.hooks());
    await initDownloadForegroundNotice();
    downloadBusy.value = true;
    await _settle();
    expect(await setDownloadForegroundNoticeForTest(false), isNull);
    await _settle();
    expect(fake.requests, 0);
    expect(fake.saves, {'downloadForegroundNotice': 'false'});
    expect(fake.notices, [true, false]);
  });

  test('quick busy flips end with notice off', () async {
    final fake = _FakePlatform(granted: true);
    resetDownloadForegroundNoticeForTest(hooks: fake.hooks());
    await initDownloadForegroundNotice();
    downloadBusy.value = true;
    downloadBusy.value = false;
    downloadBusy.value = true;
    downloadBusy.value = false;
    await _settle();
    expect(fake.notices.isEmpty || fake.notices.last == false, isTrue);
  });

  test('enabling while idle grants once and defers notice until download starts',
      () async {
    final fake = _FakePlatform(
      stored: {'downloadForegroundNotice': 'false'},
      requestResult: PermissionStatus.granted,
    );
    resetDownloadForegroundNoticeForTest(hooks: fake.hooks());
    await initDownloadForegroundNotice();

    expect(await setDownloadForegroundNoticeForTest(true), isNull);
    await _settle();
    expect(fake.requests, 1);
    expect(fake.saves, {'downloadForegroundNotice': 'true'});
    expect(downloadForegroundNotice, isTrue);
    expect(fake.notices, isEmpty);

    downloadBusy.value = true;
    await _settle();
    expect(fake.requests, 1);
    expect(fake.notices, [true]);
  });

  test('enabling when already granted skips runtime prompt', () async {
    final fake = _FakePlatform(
      granted: true,
      requestResult: PermissionStatus.permanentlyDenied,
      stored: {'downloadForegroundNotice': 'false'},
    );
    resetDownloadForegroundNoticeForTest(hooks: fake.hooks());
    await initDownloadForegroundNotice();

    expect(await setDownloadForegroundNoticeForTest(true), isNull);
    await _settle();
    expect(fake.statusChecks, greaterThan(0));
    expect(fake.requests, 0);
    expect(fake.saves, {'downloadForegroundNotice': 'true'});
    expect(downloadForegroundNotice, isTrue);
    expect(fake.notices, isEmpty);
  });
}
