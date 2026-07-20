import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/main.dart';

void main() {
  testWidgets('Ekran główny pokazuje wszystkie kafelki funkcji', (WidgetTester tester) async {
    await tester.pumpWidget(const MaszynistaApp());
    await tester.pumpAndSettle();

    expect(find.text('Zegar punktualności'), findsOneWidget);
    expect(find.text('Rozkłady i trasy'), findsOneWidget);
    expect(find.text('Zgłoś usterkę'), findsOneWidget);
    expect(find.text('Checklisty'), findsOneWidget);
  });
}
