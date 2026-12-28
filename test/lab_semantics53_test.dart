import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/lab_screen.dart';

class _ViewportCase {
  const _ViewportCase(this.name, this.size, this.textScale);

  final String name;
  final Size size;
  final double textScale;
}

class _SemanticsRecord {
  const _SemanticsRecord(this.node, this.rect);

  final SemanticsNode node;
  final Rect rect;
}

List<_SemanticsRecord> _semanticsRecords(SemanticsNode root) {
  final records = <_SemanticsRecord>[];

  void visit(SemanticsNode node, Matrix4 parentToRoot) {
    final nodeToRoot = parentToRoot.clone();
    final transform = node.transform;
    if (transform != null) {
      nodeToRoot.multiply(transform);
    }
    records.add(
      _SemanticsRecord(node, MatrixUtils.transformRect(nodeToRoot, node.rect)),
    );
    node.visitChildren((child) {
      visit(child, nodeToRoot);
      return true;
    });
  }

  visit(root, Matrix4.identity());
  return records;
}

bool _isDescendantOf(SemanticsNode node, SemanticsNode ancestor) {
  var parent = node.parent;
  while (parent != null) {
    if (identical(parent, ancestor)) return true;
    parent = parent.parent;
  }
  return false;
}

bool _containsRect(Rect outer, Rect inner) =>
    outer.left <= inner.left + 1 &&
    outer.top <= inner.top + 1 &&
    outer.right >= inner.right - 1 &&
    outer.bottom >= inner.bottom - 1;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const viewports = <_ViewportCase>[
    _ViewportCase('390x844@1x', Size(390, 844), 1),
    _ViewportCase('320x640@2x-text', Size(320, 640), 2),
  ];

  tearDown(resetDiscoverAccessForTest);

  for (final viewport in viewports) {
    for (final enabled in <bool>[false, true]) {
      testWidgets('creator watch and discovery semantics stay separate '
          '(${viewport.name}, ${enabled ? 'ON' : 'OFF'})', (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        tester.view.physicalSize = viewport.size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        configureDiscoverAccessForTest(
          readProperty: (_) async => enabled ? 'true' : 'false',
          writeProperty: (_, _) async =>
              throw StateError('test must not write discovery state'),
          initialEnabled: enabled,
          markLoaded: true,
        );

        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Builder(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(viewport.textScale)),
                  child: LabScreen(
                    discoverBuilderForTest: (_) =>
                        const Scaffold(body: Text('discovery stub')),
                    creatorWatchBuilderForTest: (_) =>
                        const Scaffold(body: Text('creator watch stub')),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('LAB_RECOMMEND_ENTRY')), findsNothing);
          final creatorFinder = find.byKey(labCreatorWatchEntryKey);
          final switchFinder = find.byKey(labDiscoverSwitchKey);
          final discoverFinder = find.byKey(labDiscoverEntryKey);
          expect(creatorFinder, findsOneWidget);
          expect(switchFinder, findsOneWidget);

          final creatorWidgetRect = tester.getRect(creatorFinder);
          final creatorNode = tester.getSemantics(creatorFinder);
          final switchNode = tester.getSemantics(switchFinder);
          final labNode = tester.getSemantics(find.byType(LabScreen));
          var root = labNode;
          while (root.parent != null) {
            root = root.parent!;
          }
          final records = _semanticsRecords(root);
          Rect globalRect(SemanticsNode node) => records
              .singleWhere((record) => identical(record.node, node))
              .rect;
          final creatorRect = globalRect(creatorNode);
          final switchRect = globalRect(switchNode);
          final creatorData = creatorNode.getSemanticsData();
          final switchData = switchNode.getSemanticsData();

          expect(creatorData.label, contains('画师关注'));
          expect(creatorData.hasAction(SemanticsAction.tap), isTrue);
          expect(creatorRect.width, closeTo(creatorWidgetRect.width, 1));
          if (viewport.textScale == 1) {
            expect(creatorRect.height, closeTo(creatorWidgetRect.height, 1));
          } else {
            expect(creatorRect.height, greaterThan(0));
            expect(
              creatorRect.height,
              lessThanOrEqualTo(creatorWidgetRect.height + 1),
            );
          }
          expect(creatorRect.overlaps(switchRect), isFalse);
          expect(creatorRect.contains(switchRect.center), isFalse);

          // A real discover toggle remains exposed as a separate actionable,
          // stateful control; no action is invoked by this regression test.
          final toggled = switchData.flagsCollection.isToggled.toBoolOrNull();
          expect(toggled, isNotNull);
          expect(switchData.hasAction(SemanticsAction.tap), isTrue);
          expect(toggled, enabled);
          expect(_isDescendantOf(switchNode, creatorNode), isFalse);

          if (enabled) {
            expect(discoverFinder, findsOneWidget);
            final discoverNode = tester.getSemantics(discoverFinder);
            final discoverRect = globalRect(discoverNode);
            expect(discoverNode.getSemanticsData().label, contains('发现筛选'));
            expect(
              discoverNode.getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
            );
            expect(identical(creatorNode.parent, discoverNode.parent), isTrue);
            expect(creatorRect.overlaps(discoverRect), isFalse);
            expect(creatorRect.overlaps(switchRect), isFalse);
            expect(_isDescendantOf(switchNode, discoverNode), isTrue);
            expect(_containsRect(discoverRect, switchRect), isTrue);
          } else {
            expect(discoverFinder, findsNothing);
            // In the clipped, large-text viewport this guards against the
            // creator-watch semantics node expanding to the whole card.
            expect(creatorRect.height, lessThan(300));
          }
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          semanticsHandle.dispose();
          resetDiscoverAccessForTest();
        }
      });
    }
  }
}
