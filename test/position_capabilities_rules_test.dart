import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/staff_position.dart';

// Strażnik przed rozjazdem tabeli "stanowisko -> uprawnienia" w Darcie
// (kPositionCapabilities) i jej kopii w firestore.rules. Reguły nie potrafią
// zaimportować Darta, więc tabela istnieje dwa razy; gdyby się rozjechały,
// aplikacja pokazywałaby przycisk, którego zapis odbija się od reguł (albo
// reguły przepuszczałyby coś, czego aplikacja nie pokazuje). Ten test czyta
// sam TEKST reguł — to, że reguły faktycznie stosują tabelę, sprawdzają
// testy na emulatorze w rules-tests/.

const _begin =
    '// BEGIN position-capabilities (wygenerowane z lib/models/capability.dart — nie edytuj ręcznie)';
const _end = '// END position-capabilities';

// Wcięcie bloku w firestore.rules (wewnątrz `match /databases/...`).
const _indent = '    ';

/// Tekst bloku dokładnie w postaci, w jakiej ma stać w firestore.rules.
/// Kolejność stabilna (StaffPosition.values, w wierszu Capability.values),
/// żeby zmiana kolejności w zbiorze w Darcie nie dawała fałszywej różnicy.
String generatePositionCapabilitiesBlock() {
  final rows = [
    for (final position in StaffPosition.values)
      "$_indent    '${position.code}': ["
          "${Capability.values.where((c) => kPositionCapabilities[position]!.contains(c)).map((c) => "'${c.code}'").join(', ')}"
          ']',
  ];
  return [
    '$_indent$_begin',
    '${_indent}function positionCapabilities() {',
    '$_indent  return {',
    rows.join(',\n'),
    '$_indent  };',
    '$_indent}',
    '$_indent$_end',
  ].join('\n');
}

/// Blok wycięty z reguł: od linii ze znacznikiem BEGIN do linii ze
/// znacznikiem END włącznie. `null`, gdy znaczników nie ma.
String? extractPositionCapabilitiesBlock(String rules) {
  final lines = rules.split('\n');
  final from = lines.indexWhere((l) => l.trim().startsWith('// BEGIN position-capabilities'));
  final to = lines.indexWhere((l) => l.trim() == _end);
  if (from < 0 || to < from) return null;
  return lines.sublist(from, to + 1).join('\n');
}

void main() {
  // `flutter test` uruchamia testy z katalogu głównego repozytorium.
  final rules = File('firestore.rules').readAsStringSync().replaceAll('\r\n', '\n');

  test('blok position-capabilities w firestore.rules jest zgodny z kPositionCapabilities', () {
    final expected = generatePositionCapabilitiesBlock();
    final actual = extractPositionCapabilitiesBlock(rules);
    expect(
      actual,
      expected,
      reason: 'Tabela uprawnień w firestore.rules rozjechała się z lib/models/capability.dart.\n'
          'Zastąp w firestore.rules cały blok między znacznikami (ze znacznikami włącznie) '
          'poniższym tekstem, uruchom testy reguł (rules-tests/README.md) i wdróż reguły:\n\n'
          '$expected\n',
    );
  });

  test('generator: każde stanowisko ma dokładnie jeden wiersz, nawet gdyby nie miało uprawnień', () {
    final block = generatePositionCapabilitiesBlock();
    for (final position in StaffPosition.values) {
      expect("'${position.code}': [".allMatches(block), hasLength(1), reason: position.code);
    }
    // Wiersz w kolejności Capability.values, niezależnie od kolejności w
    // zbiorze w Darcie.
    expect(block, contains("'mistrz_placht': ['drive', 'edit_duty_roster', 'use_break_planner']"));
    expect(block, contains("'warsztatowiec': ['manage_rolling_stock']\n"));
  });

  test('wycinanie bloku: brak znaczników to błąd, a nie cicha zgodność', () {
    expect(extractPositionCapabilitiesBlock('service cloud.firestore {}'), isNull);
    expect(extractPositionCapabilitiesBlock('  $_end\n  $_begin'), isNull);
    expect(extractPositionCapabilitiesBlock('x\n  $_begin\n  środek\n  $_end\ny'), '  $_begin\n  środek\n  $_end');
  });

  test('reguły pytają wyłącznie o istniejące kody uprawnień', () {
    // Literówka w can('...') nie jest błędem składni reguł — dawałaby po
    // prostu odmowę wszystkim poza administratorem, czyli funkcję "zepsutą
    // po cichu" dla stanowisk, które powinny ją mieć.
    final known = Capability.values.map((c) => c.code).toSet();
    final asked = RegExp(r"\bcan\('([^']*)'\)").allMatches(rules).map((m) => m.group(1)!).toSet();
    expect(asked, isNotEmpty);
    expect(asked.difference(known), isEmpty, reason: 'nieznane kody uprawnień w firestore.rules');
    // can() przyjmuje wyłącznie literał — inaczej powyższe sprawdzenie by
    // czegoś nie zobaczyło.
    final allCalls = RegExp(r'\bcan\(').allMatches(rules).length;
    final literalCalls = RegExp(r"\bcan\('[^']*'\)").allMatches(rules).length;
    const declaration = 1; // `function can(cap)`
    expect(allCalls, literalCalls + declaration);
  });

  test('reguły nie pytają już o dawne role ani o stanowisko wprost', () {
    expect(rules, isNot(contains('isInstruktorOrAdmin')));
    expect(rules, isNot(contains('canUseBreakPlanner()')));
    // Dawne `role` czytają tylko funkcje pomocnicze (isAdminData,
    // positionOf) — przez .get(), żeby brak pola nie rzucał błędu. Żadna
    // reguła nie porównuje `.role` ani `.position` bezpośrednio.
    expect(RegExp(r'\.data\.(role|position)\b').hasMatch(rules), isFalse);
  });

  test('storage.rules: administrator to flaga isAdmin albo dawna rola — jak w Darcie', () {
    final storage = File('storage.rules').readAsStringSync();
    expect(storage, contains("data.get('isAdmin', false) == true"));
    expect(storage, contains("data.get('role', '') == '$kLegacyAdminRole'"));
    expect(storage, isNot(contains('.data.role')));
  });
}
