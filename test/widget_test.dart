import 'package:flutter_test/flutter_test.dart';

import 'package:oculus_ai/main.dart';

void main() {
  testWidgets('Oculus app shows walk entry point', (WidgetTester tester) async {
    await tester.pumpWidget(const OculusApp());

    expect(find.text('OCULUS AI'), findsOneWidget);
    expect(find.text('WALK'), findsOneWidget);
  });
}
