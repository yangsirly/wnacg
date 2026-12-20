import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/official_account_screen.dart';

void main() {
  const origin = 'https://mirror-a.example';

  test('explicit official comment links accept only exact trusted routes', () {
    final base = Uri.parse(origin);
    expect(
      OfficialAccountPolicy.explicitCommentId(
        origin: base,
        target: Uri.parse('$origin/comment-index-aid-42.html'),
      ),
      42,
    );
    for (final raw in <String>[
      '$origin/comment-index-aid-0.html',
      '$origin/comment-index-aid-42.html?x=1',
      '$origin/comment-index-aid-42.html#reply',
      '$origin/comment-index-aid-42.html/extra',
      '$origin/photos-index-aid-42.html',
      'https://evil.example/comment-index-aid-42.html',
      'http://mirror-a.example/comment-index-aid-42.html',
    ]) {
      expect(
        OfficialAccountPolicy.explicitCommentId(
          origin: base,
          target: Uri.parse(raw),
        ),
        isNull,
        reason: raw,
      );
    }
    expect(
      OfficialAccountPolicy.explicitCommentId(origin: base, target: null),
      isNull,
    );
    expect(
      OfficialAccountPolicy.evaluateTopLevelNavigation(
        origin: base,
        target: Uri.parse('$origin/comment-index-aid-42.html'),
      ),
      OfficialAccountNavigationScope.disallowedBrowsing,
      reason: 'comment routes remain bridge-only after an explicit user click',
    );
  });

  test('account shortcuts are confined to the three verified read-only paths', () {
    for (final path in <String>[
      '/users-users_notify.html',
      '/users.html',
      '/users-users_guanz.html',
    ]) {
      expect(OfficialAccountPolicy.isOfficialUserAreaPath(path), isTrue);
    }
    for (final path in <String>[
      '/users-users_notify.html?x=1',
      '/users-users_guanz-id-5.html',
      '/users-save_fav-id-5.html',
      '/users-logout.html',
      '/photos-index-aid-42.html',
    ]) {
      expect(OfficialAccountPolicy.isOfficialUserAreaPath(path), isFalse);
    }
  });
}
