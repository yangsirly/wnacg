import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/update_position_store.dart';

void main() {
  test('Updates marker persists stable work identity and validates corrupt data', () async {
    final values = <String, String>{};
    final writes = <String>[];
    final store = UpdatePositionStore(
      read: (key) async => values[key] ?? '',
      write: (key, value) async {
        writes.add(value);
        values[key] = value;
      },
    );
    const scope = 'official-host:all-updates';

    await store.save(scope, const UpdatePosition(page: 3, comicId: 42, title: '作品'));
    expect(await store.load(scope), isA<UpdatePosition>()
        .having((value) => value.page, 'page', 3)
        .having((value) => value.comicId, 'comicId', 42)
        .having((value) => value.title, 'title', '作品'));
    await store.save(scope, const UpdatePosition(page: 3, comicId: 42, title: '作品'));
    expect(writes, hasLength(1));
    expect(jsonDecode(writes.single), containsPair('id', 42));

    values['updates_position52:bad'] = '{broken';
    final invalid = UpdatePositionStore(
      read: (key) async => values[key] ?? '',
      write: (_, _) async {},
    );
    expect(await invalid.load('bad'), isNull);
  });

  test('automatic failure cannot rearm recovery until a manual attempt', () {
    final recovery = PagerNetworkRecovery();
    recovery.failed(network: true);
    recovery.observe(FeedNetworkKind.offline, FeedNetworkKind.wifi);
    expect(recovery.take(), isTrue);
    expect(recovery.take(), isFalse);
    recovery.failed(network: true, automatic: true);
    recovery.observe(FeedNetworkKind.offline, FeedNetworkKind.mobile);
    expect(recovery.take(), isFalse);
    recovery.failed(network: true);
    recovery.observe(FeedNetworkKind.offline, FeedNetworkKind.mobile);
    expect(recovery.take(), isTrue);
  });

  test('off-tab recovery edges are discarded until a manual attempt', () {
    final recovery = PagerNetworkRecovery();
    recovery.failed(network: true);
    recovery.observe(
      FeedNetworkKind.offline,
      FeedNetworkKind.wifi,
      foreground: false,
    );
    expect(recovery.take(), isFalse);

    // Merely returning to the foreground cannot consume the stale edge.
    recovery.observe(FeedNetworkKind.wifi, FeedNetworkKind.wifi);
    expect(recovery.take(), isFalse);

    recovery.failed(network: true);
    recovery.observe(FeedNetworkKind.offline, FeedNetworkKind.mobile);
    expect(recovery.take(), isTrue);
  });

  test('network recovery accepts only armed offline-to-online edges', () {
    expect(
      pagerNetworkRecoveryEdge(
        armed: true,
        before: FeedNetworkKind.offline,
        after: FeedNetworkKind.wifi,
      ),
      isTrue,
    );
    expect(
      pagerNetworkRecoveryEdge(
        armed: false,
        before: FeedNetworkKind.offline,
        after: FeedNetworkKind.wifi,
      ),
      isFalse,
    );
    expect(
      pagerNetworkRecoveryEdge(
        armed: true,
        before: FeedNetworkKind.mobile,
        after: FeedNetworkKind.wifi,
      ),
      isFalse,
    );
    expect(
      pagerNetworkRecoveryEdge(
        armed: true,
        before: FeedNetworkKind.offline,
        after: FeedNetworkKind.other,
      ),
      isFalse,
    );
  });
}
