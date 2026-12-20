import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/components/images.dart';

void main() {
  test('trimmed layout retains the original height and removes both margins', () {
    const edges = ReaderTrimEdges(left: 0.1, right: 0.1);
    final size = readerTrimmedSize(const Size(1000, 1800), edges);

    expect(size.width, closeTo(800, 0.001));
    expect(size.height, 1800);
  });

  testWidgets('zero trim margins use one untrimmed image', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: buildFile(
          '/missing-reader-trim-test-image',
          100,
          100,
          cropEdges: const ReaderTrimEdges(left: 0, right: 0),
        ),
      ),
    );

    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(OverflowBox), findsNothing);
  });

  testWidgets('trimmed file layout creates only one Image', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: buildFile(
          '/missing-reader-trim-test-image',
          100,
          100,
          cropEdges: const ReaderTrimEdges(left: 0.1, right: 0.1),
        ),
      ),
    );

    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(OverflowBox), findsOneWidget);
  });

  test('ComicImage exposes opt-in reader trimming without changing default', () {
    const defaults = ComicImage(url: 'local-page');
    const enabled = ComicImage(url: 'local-page', trimReaderMargins: true);

    expect(defaults.trimReaderMargins, isFalse);
    expect(enabled.trimReaderMargins, isTrue);
  });

  testWidgets('ComicImage applies a runtime trim toggle', (tester) async {
    var enabled = false;
    late StateSetter update;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return ComicImage(
              url: 'wnacg-download://trim-toggle-test',
              trimReaderMargins: enabled,
            );
          },
        ),
      ),
    );
    expect(tester.widget<ComicImage>(find.byType(ComicImage)).trimReaderMargins,
        isFalse);

    update(() {
      enabled = true;
    });
    await tester.pump();
    expect(tester.widget<ComicImage>(find.byType(ComicImage)).trimReaderMargins,
        isTrue);

    update(() {
      enabled = false;
    });
    await tester.pump();
    expect(tester.widget<ComicImage>(find.byType(ComicImage)).trimReaderMargins,
        isFalse);
  });
}
