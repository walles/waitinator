import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waitinator/screen_wrapper.dart';

const _gitHash = String.fromEnvironment('GIT_HASH');

void main() {
  test('Version is the abbreviated git hash', () {
    expect(
        ScreenWrapper.versionText('d125e88aabbccddeeff00112233445566778899a'),
        'Version d125e88');
  });

  test('Local builds have no version', () {
    expect(ScreenWrapper.versionText(''), 'Development build');
  });

  testWidgets('The info dialog shows the version', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ScreenWrapper([])));
    await tester.tap(find.byIcon(Icons.info));
    await tester.pumpAndSettle();
    expect(find.text(ScreenWrapper.versionText(_gitHash)), findsOneWidget);
  });
}
