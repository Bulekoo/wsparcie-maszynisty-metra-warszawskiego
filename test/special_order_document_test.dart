import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/special_order.dart';
import 'package:maszynista_metra/models/special_order_template.dart';
import 'package:maszynista_metra/widgets/special_order_document.dart';

SpecialOrder _order({SpecialOrderStatus status = SpecialOrderStatus.issued}) => SpecialOrder(
      kind: SpecialOrderKind.s,
      templateVersion: kSpecialOrderTemplateS.version,
      place: SpecialOrderPlace.m1,
      station: '',
      number: '7',
      trainLabel: '5/23',
      orderDate: '2026-11-29',
      clauses: [SpecialOrderClause.fromTemplate(kSpecialOrderTemplateS, 's1b')],
      issuedByUid: 'dysp1',
      issuedByName: 'Nowak',
      issuedAt: DateTime(2026, 11, 29, 14, 5),
      recipientUid: 'masz1',
      recipientName: 'Kowalski',
      status: status,
    );

Future<void> _pump(WidgetTester tester, SpecialOrder order, {required double width, double textScale = 1}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: SpecialOrderDocument(order, textScale: textScale)),
      ),
    ),
  );
}

void main() {
  // Czcionka testowa ma kwadratowe znaki, czyli jest dużo SZERSZA niż
  // prawdziwa — jeśli nagłówek mieści się nią na 360 px w powiększeniu, to
  // zmieści się też przy dużej czcionce systemowej na telefonie maszynisty.
  testWidgets('wąski telefon, powiększony tekst: nic nie wychodzi poza ekran', (tester) async {
    await _pump(tester, _order(), width: 360, textScale: 1.25);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('ROZKAZ SZCZEGÓLNY'), findsOneWidget);
    expect(find.text(SpecialOrderStatus.issued.label), findsOneWidget);
  });

  testWidgets('na wąskim ekranie znacznik stanu schodzi POD tytuł, zamiast go ściskać', (tester) async {
    await _pump(tester, _order(), width: 360, textScale: 1.25);
    final title = tester.getRect(find.textContaining('ROZKAZ SZCZEGÓLNY'));
    final chip = tester.getRect(find.byType(SpecialOrderStatusChip));
    expect(chip.top, greaterThanOrEqualTo(title.bottom));
    // Tytuł dostaje całą szerokość karty — nie łamie się w pół słowa obok
    // znacznika (przed poprawką zostawało mu ok. 100 px).
    expect(title.width, greaterThan(250));
  });

  testWidgets('podgląd niewydanego rozkazu nie udaje, że rozkaz czeka na potwierdzenie', (tester) async {
    tester.view.physicalSize = const Size(600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: SpecialOrderDocument(_order(), draft: true))),
      ),
    );
    expect(find.text(SpecialOrderDocument.draftLabel), findsOneWidget);
    expect(find.byType(SpecialOrderStatusChip), findsNothing);
    expect(find.textContaining('czeka na potwierdzenie'), findsNothing);
    expect(find.text('Otrzymał: Kowalski — rozkaz jeszcze niewydany'), findsOneWidget);
    // Treść jest ta sama co po wydaniu.
    expect(find.textContaining('ROZKAZ SZCZEGÓLNY'), findsOneWidget);
    expect(find.text('1. Zezwalam:'), findsOneWidget);
  });

  testWidgets('na szerokim ekranie znacznik stoi obok tytułu, przy prawej krawędzi', (tester) async {
    await _pump(tester, _order(status: SpecialOrderStatus.acknowledged), width: 1200);
    final title = tester.getRect(find.textContaining('ROZKAZ SZCZEGÓLNY'));
    final chip = tester.getRect(find.byType(SpecialOrderStatusChip));
    expect(chip.left, greaterThan(title.right));
    expect(chip.center.dy, closeTo(title.center.dy, 12));
  });
}
