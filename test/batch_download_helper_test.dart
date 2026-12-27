import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart'
    show
        downloadStatusFailed,
        downloadStatusPaused,
        downloadStatusPending,
        downloadStatusSuccess;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/screens/components/batch_download_helper.dart';

ComicSimple _comic(int id, [String? title]) =>
    ComicSimple(id: id, title: title ?? '作品 $id', cover: '', favouriteId: 0);

Widget _hostApp({required Future<void> Function(BuildContext) onTrigger}) {
  return MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: ElevatedButton(
            onPressed: () => onTrigger(context),
            child: const Text('TRIGGER'),
          ),
        ),
      ),
    ),
  );
}

FeedNetworkPolicy _testPolicy({
  required bool downloadOnlyWifi,
  required FeedNetworkKind kind,
}) {
  final policy = FeedNetworkPolicy.forTesting(
    loadProperty: () async => '',
    saveProperty: (_) async {},
    monitorNetwork: false,
  );
  policy.setDownloadOnlyWifi(downloadOnlyWifi);
  policy.debugSetKind(kind);
  return policy;
}

void main() {
  testWidgets(
    'deduplicates by ID, skips completed & pending, keeps failed/paused eligible, and enqueues on confirm',
    (tester) async {
      final pushed = <List<ComicSimple>>[];
      BatchDownloadOutcome? outcome;
      final policy = _testPolicy(
        downloadOnlyWifi: false,
        kind: FeedNetworkKind.mobile,
      );

      await tester.pumpWidget(
        _hostApp(
          onTrigger: (context) async {
            outcome = await confirmAndEnqueueBatchDownload(
              context,
              sourceLabel: '测试清单',
              comics: <ComicSimple>[
                _comic(1),
                _comic(1, '重复1'),
                _comic(2),
                _comic(3),
                _comic(4),
                _comic(5),
              ],
              statusLookupForTest: (_) async => const <int, int>{
                1: downloadStatusSuccess,
                2: downloadStatusPending,
                3: downloadStatusFailed,
                4: downloadStatusPaused,
              },
              pushToDownloadsForTest: (list) async => pushed.add(list),
              networkPolicyForTest: policy,
            );
          },
        ),
      );

      await tester.tap(find.text('TRIGGER'));
      await tester.pumpAndSettle();

      expect(find.byKey(batchDownloadConfirmDialogKey), findsOneWidget);
      expect(find.text('批量下载确认'), findsOneWidget);
      expect(find.text('将加入下载队列：3 部作品'), findsOneWidget);
      expect(find.text('已跳过：2 部（已下载或在下载队列中）'), findsOneWidget);
      expect(find.byKey(batchDownloadWifiNoticeKey), findsNothing);

      await tester.tap(find.byKey(batchDownloadConfirmButtonKey));
      await tester.pumpAndSettle();

      expect(pushed, hasLength(1));
      expect(pushed.single.map((c) => c.id).toList(), <int>[3, 4, 5]);
      expect(outcome?.confirmed, isTrue);
      expect(outcome?.queuedCount, 3);
      expect(outcome?.skippedCount, 2);
      expect(outcome?.wifiPausedNoticeShown, isFalse);
      expect(find.text('已将 3 部作品加入下载队列（已跳过 2 部）'), findsOneWidget);
    },
  );

  testWidgets(
    'short-circuits with SnackBar and no dialog when all items are already downloaded or pending',
    (tester) async {
      var pushCalls = 0;
      BatchDownloadOutcome? outcome;

      await tester.pumpWidget(
        _hostApp(
          onTrigger: (context) async {
            outcome = await confirmAndEnqueueBatchDownload(
              context,
              comics: <ComicSimple>[_comic(10), _comic(20)],
              statusLookupForTest: (_) async => const <int, int>{
                10: downloadStatusSuccess,
                20: downloadStatusPending,
              },
              pushToDownloadsForTest: (_) async {
                pushCalls += 1;
              },
            );
          },
        ),
      );

      await tester.tap(find.text('TRIGGER'));
      await tester.pumpAndSettle();

      expect(find.byKey(batchDownloadConfirmDialogKey), findsNothing);
      expect(pushCalls, 0);
      expect(outcome?.confirmed, isFalse);
      expect(outcome?.queuedCount, 0);
      expect(outcome?.skippedCount, 2);
      expect(find.text('所选作品均已下载或在下载队列中'), findsOneWidget);
    },
  );

  testWidgets(
    'shows Wi-Fi-only pause notice when downloadOnlyWifi is enabled without Wi-Fi and respects cancel',
    (tester) async {
      var pushCalls = 0;
      BatchDownloadOutcome? outcome;
      final policy = _testPolicy(
        downloadOnlyWifi: true,
        kind: FeedNetworkKind.mobile,
      );

      await tester.pumpWidget(
        _hostApp(
          onTrigger: (context) async {
            outcome = await confirmAndEnqueueBatchDownload(
              context,
              comics: <ComicSimple>[_comic(101)],
              statusLookupForTest: (_) async => const <int, int>{},
              pushToDownloadsForTest: (_) async {
                pushCalls += 1;
              },
              networkPolicyForTest: policy,
            );
          },
        ),
      );

      await tester.tap(find.text('TRIGGER'));
      await tester.pumpAndSettle();

      expect(find.byKey(batchDownloadWifiNoticeKey), findsOneWidget);
      await tester.tap(find.byKey(batchDownloadCancelButtonKey));
      await tester.pumpAndSettle();

      expect(pushCalls, 0);
      expect(outcome?.confirmed, isFalse);
      expect(outcome?.queuedCount, 0);
      expect(outcome?.wifiPausedNoticeShown, isTrue);
    },
  );

  testWidgets('shows failure SnackBar when pushToDownloads throws', (
    tester,
  ) async {
    BatchDownloadOutcome? outcome;
    final policy = _testPolicy(
      downloadOnlyWifi: false,
      kind: FeedNetworkKind.wifi,
    );

    await tester.pumpWidget(
      _hostApp(
        onTrigger: (context) async {
          outcome = await confirmAndEnqueueBatchDownload(
            context,
            comics: <ComicSimple>[_comic(201)],
            statusLookupForTest: (_) async => const <int, int>{},
            pushToDownloadsForTest: (_) async {
              throw StateError('disk full');
            },
            networkPolicyForTest: policy,
          );
        },
      ),
    );

    await tester.tap(find.text('TRIGGER'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(batchDownloadConfirmButtonKey));
    await tester.pumpAndSettle();

    expect(outcome?.confirmed, isFalse);
    expect(outcome?.queuedCount, 0);
    expect(find.text('加入下载队列失败，请重试'), findsOneWidget);
  });
}
