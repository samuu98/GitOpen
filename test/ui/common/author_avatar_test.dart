import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitopen/ui/common/author_avatar.dart';

void main() {
  Future<void> pump(WidgetTester tester, {required bool? fromGravatar}) {
    const avatar = AuthorAvatar(name: 'Ada Rossi', email: 'ada@meridian.dev');
    return tester.pumpWidget(
      MaterialApp(
        home: fromGravatar == null
            ? avatar
            : AuthorPictures(fromGravatar: fromGravatar, child: avatar),
      ),
    );
  }

  testWidgets('asks Gravatar unless the pictures are off', (tester) async {
    for (final fromGravatar in [null, true]) {
      await pump(tester, fromGravatar: fromGravatar);
      expect(find.byType(Image), findsOneWidget);
    }
    tester.takeException();
  });

  testWidgets('without pictures nothing is asked and the initials show', (
    tester,
  ) async {
    await pump(tester, fromGravatar: false);
    expect(find.byType(Image), findsNothing);
    expect(find.text('AR'), findsOneWidget);
  });
}
