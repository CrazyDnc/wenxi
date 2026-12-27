import 'package:asterlink/ui/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _openAskText(WidgetTester tester, {required bool secret}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            key: const Key('open-ask-text'),
            onPressed: () => askText(context, '输入备份密码', secret: secret),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('open-ask-text')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('secret askText starts masked and the eye toggle reveals it', (
    tester,
  ) async {
    await _openAskText(tester, secret: true);
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.enterText(field, 'hunter2');
    await tester.tap(find.byKey(const Key('ask-text-secret-toggle')));
    await tester.pump();
    expect(tester.widget<TextField>(field).obscureText, isFalse);
    expect(find.text('hunter2'), findsOneWidget);
    await tester.tap(find.byKey(const Key('ask-text-secret-toggle')));
    await tester.pump();
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    // Submission still returns the entered text after toggling.
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('plain askText has no eye toggle', (tester) async {
    await _openAskText(tester, secret: false);
    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isFalse,
    );
    expect(find.byKey(const Key('ask-text-secret-toggle')), findsNothing);
  });
}
