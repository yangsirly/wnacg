import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/account.dart';
import 'package:wnacg/backend/favorite_import/batch_favorite.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/lab/share/reading_list_entry.dart';
import 'package:wnacg/screens/batch_favorite_screen.dart';

void main() {
  setUp(() {
    resetLoginStateForTest();
  });

  List<ReadingListWorkEntry> works(int count) => <ReadingListWorkEntry>[
    for (var i = 1; i <= count; i++)
      ReadingListWorkEntry(
        id: i,
        title: '作品 $i',
        sourceHost: 'https://example.invalid',
      ),
  ];

  testWidgets('resets old result and resume state when switching folder', (
    tester,
  ) async {
    final partitions = const <FavoritesPartitionDto>[
      FavoritesPartitionDto(id: 1, name: '分组一'),
      FavoritesPartitionDto(id: 2, name: '分组二'),
    ];
    var callCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: BatchFavoriteScreen(
          works: works(2),
          loadPartitions: () async => partitions,
          loadExistingIds: (_) async => <int>{},
          favorite: (id, partitionId) async {
            callCount++;
            if (callCount == 2) {
              throw AccountException(
                AccountErrorKind.invalidResponse,
                'cloudflare challenge',
                stage: AccountFailureStage.challengeOrBlocked,
              );
            }
          },
          wait: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('开始添加'));
    await tester.pumpAndSettle();
    expect(find.text('继续'), findsOneWidget);
    expect(find.textContaining('成功 1'), findsOneWidget);

    await tester.tap(find.text('分组一'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分组二').last);
    await tester.pumpAndSettle();

    expect(find.text('继续'), findsNothing);
    expect(find.textContaining('成功 1'), findsNothing);
  });

  testWidgets(
    'resume re-reads existing IDs, drops old paused step and counts once',
    (tester) async {
      var readCount = 0;
      var challengeOnce = true;
      final written = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: BatchFavoriteScreen(
            works: works(3),
            loadPartitions: () async => const <FavoritesPartitionDto>[
              FavoritesPartitionDto(id: 1, name: '默认'),
            ],
            loadExistingIds: (_) async {
              readCount++;
              return readCount == 1 ? <int>{} : <int>{2};
            },
            favorite: (id, _) async {
              written.add(id);
              if (id == 2 && challengeOnce) {
                challengeOnce = false;
                throw AccountException(
                  AccountErrorKind.invalidResponse,
                  'cloudflare challenge',
                  stage: AccountFailureStage.challengeOrBlocked,
                );
              }
            },
            wait: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('开始添加'));
      await tester.pumpAndSettle();
      expect(find.text('继续'), findsOneWidget);

      await tester.tap(find.text('继续'));
      await tester.pumpAndSettle();

      expect(readCount, 2);
      expect(written, [1, 2, 3]);
      expect(find.text('继续'), findsNothing);
      expect(find.text('成功 2，已存在跳过 1，失败 0'), findsOneWidget);
      expect(find.text('站点要求验证，已暂停'), findsNothing);
    },
  );

  testWidgets('incomplete prefetch stops without writing', (tester) async {
    final written = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: BatchFavoriteScreen(
          works: works(2),
          loadPartitions: () async => const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 1, name: '默认'),
          ],
          loadExistingIds: (_) async {
            throw const FavoriteIdsIncompleteException('收藏夹页数超过安全上限');
          },
          favorite: (id, _) async => written.add(id),
          wait: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('开始添加'));
    await tester.pumpAndSettle();

    expect(written, isEmpty);
    expect(find.textContaining('安全上限'), findsOneWidget);
  });

  testWidgets('stops and clears result when login session version changes', (
    tester,
  ) async {
    final written = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: BatchFavoriteScreen(
          works: works(2),
          loadPartitions: () async => const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 1, name: '默认'),
          ],
          loadExistingIds: (_) async {
            resetLoginStateForTest();
            return <int>{};
          },
          favorite: (id, _) async => written.add(id),
          wait: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('开始添加'));
    await tester.pumpAndSettle();

    expect(written, isEmpty);
    expect(find.textContaining('账号或站点已变化'), findsOneWidget);
  });

  testWidgets('scrolls 1000-step result cleanly with SliverList.builder', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: BatchFavoriteScreen(
          works: works(1000),
          loadPartitions: () async => const <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 1, name: '默认'),
          ],
          loadExistingIds: (_) async => <int>{},
          favorite: (_, _) async {},
          wait: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('开始添加'));
    await tester.pumpAndSettle();
    expect(find.text('成功 1000，已存在跳过 0，失败 0'), findsOneWidget);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -4000));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'streams live progress, counters, and renders comic titles with #comicId fallback',
    (tester) async {
      final firstCompleter = Completer<void>();
      final secondCompleter = Completer<void>();
      final customWorks = <ReadingListWorkEntry>[
        ReadingListWorkEntry(
          id: 101,
          title: '夏夜物语 第1卷',
          sourceHost: 'https://example.invalid',
        ),
        ReadingListWorkEntry(
          id: 202,
          title: '   ',
          sourceHost: 'https://example.invalid',
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: BatchFavoriteScreen(
            works: customWorks,
            loadPartitions: () async => const <FavoritesPartitionDto>[
              FavoritesPartitionDto(id: 1, name: '默认'),
            ],
            loadExistingIds: (_) async => <int>{},
            favorite: (id, _) {
              if (id == 101) {
                return firstCompleter.future;
              }
              return secondCompleter.future;
            },
            wait: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('开始添加'));
      await tester.pump();

      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('正在写入 0 / 2'), findsOneWidget);
      expect(find.text('当前：夏夜物语 第1卷'), findsOneWidget);

      // Complete first comic -> live progress, counters, and title row update immediately.
      firstCompleter.complete();
      await tester.pump();

      expect(find.text('正在写入 1 / 2'), findsOneWidget);
      expect(find.text('成功 1，已存在跳过 0，失败 0'), findsOneWidget);
      expect(find.text('夏夜物语 第1卷'), findsOneWidget);
      expect(find.text('#101 · 已添加'), findsOneWidget);

      // Fail second comic (empty title) -> falls back to #202 with failure status.
      secondCompleter.completeError(Exception('boom'));
      await tester.pumpAndSettle();

      expect(find.text('成功 1，已存在跳过 0，失败 1'), findsOneWidget);
      expect(find.text('夏夜物语 第1卷'), findsOneWidget);
      expect(find.text('#101 · 已添加'), findsOneWidget);
      expect(find.text('#202'), findsOneWidget);
      expect(find.text('写入失败'), findsOneWidget);
    },
  );
}
