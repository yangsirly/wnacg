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
      testWidgets('recommendation and discovery semantics stay separate '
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
                    recommendBuilderForTest: (_) =>
                        const Scaffold(body: Text('recommendation stub')),
                    discoverBuilderForTest: (_) =>
                        const Scaffold(body: Text('discovery stub')),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final recFinder = find.byKey(labRecommendEntryKey);
          final switchFinder = find.byKey(labDiscoverSwitchKey);
          final discoverFinder = find.byKey(labDiscoverEntryKey);
          expect(recFinder, findsOneWidget);
          expect(switchFinder, findsOneWidget);

          final recWidgetRect = tester.getRect(recFinder);
          final recNode = tester.getSemantics(recFinder);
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
          final recRect = globalRect(recNode);
          final switchRect = globalRect(switchNode);
          final recData = recNode.getSemanticsData();
          final switchData = switchNode.getSemanticsData();

          expect(recData.label, contains('阅读偏好'));
          expect(recData.hasAction(SemanticsAction.tap), isTrue);
          expect(recRect.height, closeTo(recWidgetRect.height, 1));
          expect(recRect.width, closeTo(recWidgetRect.width, 1));
          expect(recRect.overlaps(switchRect), isFalse);
          expect(recRect.contains(switchRect.center), isFalse);

          // A real discover toggle remains exposed as a separate actionable,
          // stateful control; no action is invoked by this regression test.
          final toggled = switchData.flagsCollection.isToggled.toBoolOrNull();
          expect(toggled, isNotNull);
          expect(switchData.hasAction(SemanticsAction.tap), isTrue);
          expect(toggled, enabled);
          expect(_isDescendantOf(switchNode, recNode), isFalse);

          if (enabled) {
            expect(discoverFinder, findsOneWidget);
            final discoverNode = tester.getSemantics(discoverFinder);
            final discoverRect = globalRect(discoverNode);
            expect(discoverNode.getSemanticsData().label, contains('发现筛选'));
            expect(
              discoverNode.getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
            );
            expect(identical(recNode.parent, discoverNode.parent), isTrue);
            expect(recRect.overlaps(discoverRect), isFalse);
            expect(recRect.overlaps(switchRect), isFalse);
            expect(_isDescendantOf(switchNode, discoverNode), isTrue);
            expect(_containsRect(discoverRect, switchRect), isTrue);
          } else {
            expect(discoverFinder, findsNothing);
            // In the clipped, large-text viewport this guards against the
            // recommendation semantics node expanding to the whole card.
            expect(recRect.height, lessThan(300));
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
