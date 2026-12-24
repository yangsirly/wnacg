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

  testWidgets('openReadingListFavoriteImport prompts login when logged out', (
    tester,
  ) async {
    var openedLogin = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => openReadingListFavoriteImport(
                context,
                works: works(2),
                listName: '测试清单',
                isLoggedIn: () => false,
                openLogin: (_) async => openedLogin = true,
              ),
              child: const Text('触发导入'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('触发导入'));
    await tester.pumpAndSettle();

    expect(find.text('请先登录 WNACG 账号'), findsOneWidget);
    await tester.tap(find.text('去登录'));
    await tester.pumpAndSettle();

    expect(openedLogin, isTrue);
  });

  testWidgets(
    'openReadingListFavoriteImport imports into an existing folder immediately',
    (tester) async {
      final written = <(int, int)>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => openReadingListFavoriteImport(
                  context,
                  works: works(2),
                  listName: '外部收藏',
                  isLoggedIn: () => true,
                  loadPartitions: () async => const <FavoritesPartitionDto>[
                    FavoritesPartitionDto(id: 1, name: '默认收藏'),
                    FavoritesPartitionDto(id: 2, name: '精选合集'),
                  ],
                  loadExistingIds: (_) async => <int>{},
                  favorite: (comicId, partitionId) async {
                    written.add((comicId, partitionId));
                  },
                  wait: (_) async {},
                ),
                child: const Text('触发导入'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('触发导入'));
      await tester.pumpAndSettle();

      expect(find.byKey(batchFavoriteTargetDialogKey), findsOneWidget);
      await tester.tap(find.text('精选合集'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始导入'));
      await tester.pumpAndSettle();

      expect(find.byKey(batchFavoriteScreenKey), findsOneWidget);
      expect(written, <(int, int)>[(1, 2), (2, 2)]);
      expect(find.text('成功 2，已存在跳过 0，失败 0'), findsOneWidget);
    },
  );

  testWidgets(
    'openReadingListFavoriteImport creates folder prefilled with listName and imports immediately',
    (tester) async {
      final partitions = <FavoritesPartitionDto>[
        const FavoritesPartitionDto(id: 1, name: '默认收藏'),
      ];
      String? createdName;
      final written = <(int, int)>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => openReadingListFavoriteImport(
                  context,
                  works: works(2),
                  listName: '我的哔咔清单',
                  isLoggedIn: () => true,
                  loadPartitions: () async =>
                      List<FavoritesPartitionDto>.of(partitions),
                  createPartition: (name) async {
                    createdName = name;
                    partitions.add(FavoritesPartitionDto(id: 99, name: name));
                  },
                  loadExistingIds: (_) async => <int>{},
                  favorite: (comicId, partitionId) async {
                    written.add((comicId, partitionId));
                  },
                  wait: (_) async {},
                ),
                child: const Text('触发导入'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('触发导入'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(batchFavoriteCreateFolderButtonKey));
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(
        find.byKey(batchFavoriteNewFolderNameFieldKey),
      );
      expect(field.controller!.text, '我的哔咔清单');

      await tester.tap(find.byKey(batchFavoriteNewFolderConfirmKey));
      await tester.pumpAndSettle();

      expect(createdName, '我的哔咔清单');
      expect(find.byKey(batchFavoriteScreenKey), findsOneWidget);
      expect(written, <(int, int)>[(1, 99), (2, 99)]);
      expect(find.text('成功 2，已存在跳过 0，失败 0'), findsOneWidget);
    },
  );

  testWidgets(
    'target dialog shows styled error banner with Retry button and hides empty-folder fallback on load failure',
    (tester) async {
      var loadAttempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => openReadingListFavoriteImport(
                  context,
                  works: works(2),
                  listName: '测试清单',
                  isLoggedIn: () => true,
                  loadPartitions: () async {
                    loadAttempts++;
                    if (loadAttempts == 1) {
                      throw Exception('network timeout');
                    }
                    return const <FavoritesPartitionDto>[
                      FavoritesPartitionDto(id: 7, name: '恢复后的分组'),
                    ];
                  },
                  loadExistingIds: (_) async => <int>{},
                  favorite: (_, _) async {},
                  wait: (_) async {},
                ),
                child: const Text('触发导入'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('触发导入'));
      await tester.pumpAndSettle();

      expect(find.byKey(batchFavoriteTargetDialogKey), findsOneWidget);
      expect(find.byKey(batchFavoriteTargetErrorBannerKey), findsOneWidget);
      expect(find.text('读取收藏夹分组失败，请重试'), findsOneWidget);
      expect(find.text('暂无可用收藏夹，可点击下方「新建收藏夹」。'), findsNothing);

      // Tapping Retry reloads partitions in place.
      await tester.tap(
        find.descendant(
          of: find.byKey(batchFavoriteTargetErrorBannerKey),
          matching: find.text('重试'),
        ),
      );
      await tester.pumpAndSettle();

      expect(loadAttempts, 2);
      expect(find.byKey(batchFavoriteTargetErrorBannerKey), findsNothing);
      expect(find.text('恢复后的分组'), findsOneWidget);
    },
  );

  testWidgets(
    'BatchFavoriteScreen shows styled error banner with Retry/Refresh on folder load and unconfirmed creation errors',
    (tester) async {
      var loadCount = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: BatchFavoriteScreen(
            works: works(2),
            listName: '测试清单',
            loadPartitions: () async {
              loadCount++;
              if (loadCount == 1) {
                throw Exception('mirror timeout');
              }
              return const <FavoritesPartitionDto>[
                FavoritesPartitionDto(id: 1, name: '默认分组'),
              ];
            },
            createPartition: (_) async {},
            loadExistingIds: (_) async => <int>{},
            favorite: (_, _) async {},
            wait: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Folder load failure shows styled error banner with Retry.
      expect(find.byKey(batchFavoriteErrorBannerKey), findsOneWidget);
      expect(find.text('读取收藏夹分组失败'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byKey(batchFavoriteErrorBannerKey),
          matching: find.text('重试'),
        ),
      );
      await tester.pumpAndSettle();

      expect(loadCount, 2);
      expect(find.byKey(batchFavoriteErrorBannerKey), findsNothing);
      expect(find.text('默认分组'), findsOneWidget);

      // Creating a folder that doesn't appear in refreshed list shows Refresh button.
      await tester.tap(find.byKey(batchFavoriteCreateFolderButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(batchFavoriteNewFolderConfirmKey));
      await tester.pumpAndSettle();

      expect(find.byKey(batchFavoriteErrorBannerKey), findsOneWidget);
      expect(find.textContaining('未在列表中确认该收藏夹'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byKey(batchFavoriteErrorBannerKey),
          matching: find.text('刷新'),
        ),
      );
      await tester.pumpAndSettle();

      expect(loadCount, 4);
      expect(find.byKey(batchFavoriteErrorBannerKey), findsNothing);
    },
  );

  testWidgets(
    'generic mid-run exception preserves completed steps, promotes Continue above Restart, and resumes from nextIndex',
    (tester) async {
      final written = <int>[];
      var waitCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: BatchFavoriteScreen(
            works: works(3),
            loadPartitions: () async => const <FavoritesPartitionDto>[
              FavoritesPartitionDto(id: 1, name: '默认'),
            ],
            loadExistingIds: (_) async => <int>{},
            favorite: (id, _) async {
              written.add(id);
            },
            wait: (_) async {
              waitCalls++;
              if (waitCalls == 1) {
                throw StateError('transient socket drop');
              }
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('开始添加'));
      await tester.pumpAndSettle();

      // Item 1 completed before generic error -> preserved in paused state.
      expect(written, [1]);
      expect(find.byKey(batchFavoriteErrorBannerKey), findsOneWidget);
      expect(find.text('批量添加中断，请稍后继续'), findsOneWidget);
      expect(find.text('成功 1，已存在跳过 0，失败 0'), findsOneWidget);
      expect(find.text('作品 1'), findsOneWidget);

      // Continue is primary FilledButton positioned above Restart OutlinedButton.
      final continueFinder = find.widgetWithText(FilledButton, '继续');
      final restartFinder = find.widgetWithText(OutlinedButton, '重新开始');
      expect(continueFinder, findsOneWidget);
      expect(restartFinder, findsOneWidget);
      expect(
        tester.getTopLeft(continueFinder).dy,
        lessThan(tester.getTopLeft(restartFinder).dy),
      );

      // Tapping Continue resumes from index 1 (comic 2 and 3) without re-writing comic 1.
      await tester.tap(continueFinder);
      await tester.pumpAndSettle();

      expect(written, [1, 2, 3]);
      expect(find.byKey(batchFavoriteErrorBannerKey), findsNothing);
      expect(find.text('成功 3，已存在跳过 0，失败 0'), findsOneWidget);
    },
  );

  testWidgets(
    'PopScope blocks back navigation while running and confirms before pausing and leaving',
    (tester) async {
      final firstCompleter = Completer<void>();
      final written = <int>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => BatchFavoriteScreen(
                        works: works(2),
                        loadPartitions: () async =>
                            const <FavoritesPartitionDto>[
                              FavoritesPartitionDto(id: 1, name: '默认'),
                            ],
                        loadExistingIds: (_) async => <int>{},
                        favorite: (id, _) {
                          written.add(id);
                          if (id == 1) {
                            return firstCompleter.future;
                          }
                          return Future<void>.value();
                        },
                        wait: (_) async {},
                      ),
                    ),
                  );
                },
                child: const Text('打开批量添加'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('打开批量添加'));
      await tester.pumpAndSettle();
      expect(find.byKey(batchFavoriteScreenKey), findsOneWidget);

      // Start running; comic 1 stays in flight.
      await tester.tap(find.text('开始添加'));
      await tester.pump();
      expect(find.text('正在写入 0 / 2'), findsOneWidget);

      // Attempt back navigation -> blocked by PopScope and shows confirmation dialog.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('正在批量写入收藏夹'), findsOneWidget);
      expect(find.byKey(batchFavoriteScreenKey), findsOneWidget);

      // Tapping 继续写入 keeps the user on BatchFavoriteScreen.
      await tester.tap(find.text('继续写入'));
      await tester.pumpAndSettle();
      expect(find.byKey(batchFavoriteScreenKey), findsOneWidget);

      // Attempt back navigation again and confirm leaving.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('暂停并离开'));
      await tester.pumpAndSettle();

      expect(find.byKey(batchFavoriteScreenKey), findsNothing);
      expect(find.text('打开批量添加'), findsOneWidget);

      // Completing the in-flight future does not write comic 2.
      firstCompleter.complete();
      await tester.pumpAndSettle();
      expect(written, [1]);
    },
  );
}
