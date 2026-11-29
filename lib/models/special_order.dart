import 'package:cloud_firestore/cloud_firestore.dart';

import 'special_order_template.dart';

/// Oznaczenie miejsca w nagłówku rozkazu.
enum SpecialOrderPlace { m1, m2, stp }

extension SpecialOrderPlaceInfo on SpecialOrderPlace {
  /// Kod w Firestore i na rozkazie — kontrakt, nie zmieniać.
  String get code => switch (this) {
        SpecialOrderPlace.m1 => 'M1',
        SpecialOrderPlace.m2 => 'M2',
        SpecialOrderPlace.stp => 'STP',
      };

  static SpecialOrderPlace fromCode(String? code) =>
      SpecialOrderPlace.values.firstWhere((p) => p.code == code, orElse: () => SpecialOrderPlace.m1);
}

/// Stan rozkazu. Rozkaz jest dyktowany przez radio; aplikacja zapisuje jego
/// treść i to, co się z nim stało:
///  - [issued] — wydany, czeka na potwierdzenie maszynisty,
///  - [acknowledged] — maszynista potwierdził treść i odbiór („Otrzymał"),
///  - [revoked] — odwołany przez wydającego (np. „ruch dwukierunkowy do
///    odwołania"); treść zostaje do wglądu.
enum SpecialOrderStatus { issued, acknowledged, revoked }

extension SpecialOrderStatusInfo on SpecialOrderStatus {
  String get code => name;

  String get label => switch (this) {
        SpecialOrderStatus.issued => 'Czeka na potwierdzenie',
        SpecialOrderStatus.acknowledged => 'Potwierdzony',
        SpecialOrderStatus.revoked => 'Odwołany',
      };

  static SpecialOrderStatus fromCode(String? code) =>
      SpecialOrderStatus.values.firstWhere((s) => s.code == code, orElse: () => SpecialOrderStatus.issued);
}

/// Jeden zaznaczony punkt rozkazu z uzupełnionymi polami.
class SpecialOrderClause {
  /// Identyfikator punktu we wzorze (np. `s1a`).
  final String templateId;

  /// Tytuł działu wzoru w chwili wydania (np. „1. Zezwalam:").
  final String sectionTitle;

  /// Wartości pól punktu (klucz pola → wpisana wartość).
  final Map<String, String> values;

  /// Wiersze tabeli (tylko punkty z tabelą, np. „zmniejszyć szybkość jazdy").
  final List<Map<String, String>> rows;

  /// Gotowe brzmienie punktu z chwili wydania. To ONO jest treścią rozkazu —
  /// wyświetlanie nigdy nie składa tekstu ponownie ze wzoru, bo wzór może
  /// się zmienić, a rozkaz, który maszynista potwierdził, nie.
  final String text;

  const SpecialOrderClause({
    required this.templateId,
    required this.sectionTitle,
    required this.text,
    this.values = const {},
    this.rows = const [],
  });

  /// Składa punkt ze wzoru — jedyne miejsce, w którym tekst powstaje.
  factory SpecialOrderClause.fromTemplate(
    SpecialOrderTemplate template,
    String clauseId, {
    Map<String, String> values = const {},
    List<Map<String, String>> rows = const [],
  }) {
    final clause = template.clause(clauseId);
    if (clause == null) {
      throw ArgumentError('Wzór rozkazu ${template.kind.code} nie ma punktu $clauseId');
    }
    final normalized = {
      for (final f in clause.fields) f.key: normalizeOrderFieldValue(f.type, values[f.key] ?? ''),
    };
    final table = clause.table;
    final normalizedRows = table == null
        ? const <Map<String, String>>[]
        : [
            for (final row in rows)
              {for (final c in table.columns) c.key: normalizeOrderFieldValue(c.type, row[c.key] ?? '')},
          ];
    return SpecialOrderClause(
      templateId: clauseId,
      sectionTitle: template.sectionOf(clauseId)!.title,
      values: normalized,
      rows: normalizedRows,
      text: renderOrderClause(clause, normalized, rows: normalizedRows),
    );
  }

  Map<String, dynamic> toMap() => {
        'templateId': templateId,
        'sectionTitle': sectionTitle,
        'text': text,
        if (values.isNotEmpty) 'values': values,
        if (rows.isNotEmpty) 'rows': rows,
      };

  factory SpecialOrderClause.fromMap(Map<String, dynamic> map) => SpecialOrderClause(
        templateId: map['templateId'] as String? ?? '',
        sectionTitle: map['sectionTitle'] as String? ?? '',
        text: map['text'] as String? ?? '',
        values: (map['values'] as Map?)?.map((k, v) => MapEntry('$k', '$v')) ?? const {},
        rows: [
          for (final row in (map['rows'] as List? ?? const []))
            if (row is Map) row.map((k, v) => MapEntry('$k', '$v')),
        ],
      );
}

/// Rozkaz szczególny „S" lub „O" wydany maszyniście jednego pociągu.
///
/// Treść (nagłówek i punkty) jest NIEZMIENNA od chwili wydania — reguły
/// Firestore pozwalają potem zmienić wyłącznie pola potwierdzenia
/// (maszynista) i odwołania (wydający). Pomyłkę poprawia się odwołaniem
/// rozkazu i wydaniem nowego, tak jak na papierze.
class SpecialOrder {
  static const int schemaVersion = 1;

  final String id;
  final SpecialOrderKind kind;
  final int templateVersion;

  /// Oznaczenie miejsca: M1 / M2 / STP.
  final SpecialOrderPlace place;

  /// Stacja — tylko gdy rozkaz wydaje dyżurny stacji; pusta, gdy dyspozytor.
  final String station;

  final String number;

  /// „dla pociągu …" — tak, jak wpisał wydający (np. obieg/pociąg).
  final String trainLabel;

  /// „dnia" — data kalendarzowa wydania, yyyy-MM-dd. Osobne pole (obok
  /// [issuedAt]), bo po nim wyszukuje się rozkazy z danego dnia.
  final String orderDate;

  final List<SpecialOrderClause> clauses;

  /// „Wydał".
  final String issuedByUid;
  final String issuedByName;
  final DateTime issuedAt;

  /// „Przekazał" — gdy rozkaz przekazywała inna osoba niż wydający.
  final String relayedByName;
  final DateTime? relayedAt;

  /// Adresat: maszynista prowadzący pociąg w chwili wydania.
  final String recipientUid;
  final String recipientName;

  final SpecialOrderStatus status;

  /// „Otrzymał" — wypełniane, gdy maszynista potwierdzi treść i odbiór.
  final String acknowledgedByName;
  final DateTime? acknowledgedAt;

  final String revokedByUid;
  final String revokedByName;
  final DateTime? revokedAt;
  final String revokeReason;

  const SpecialOrder({
    this.id = '',
    required this.kind,
    required this.templateVersion,
    required this.place,
    this.station = '',
    required this.number,
    required this.trainLabel,
    required this.orderDate,
    required this.clauses,
    required this.issuedByUid,
    required this.issuedByName,
    required this.issuedAt,
    this.relayedByName = '',
    this.relayedAt,
    required this.recipientUid,
    required this.recipientName,
    this.status = SpecialOrderStatus.issued,
    this.acknowledgedByName = '',
    this.acknowledgedAt,
    this.revokedByUid = '',
    this.revokedByName = '',
    this.revokedAt,
    this.revokeReason = '',
  });

  bool get awaitsAcknowledgement => status == SpecialOrderStatus.issued;

  /// Ten sam rozkaz z dopisanym potwierdzeniem („Otrzymał …"). Treść
  /// zostaje nietknięta — kopia powstaje przez zapis i odczyt wszystkich
  /// pól ([toFirestore]/[SpecialOrder.fromFirestore]), więc nowe pole
  /// modelu nie zniknie z niej po cichu, jak przy ręcznym przepisywaniu.
  SpecialOrder acknowledgedCopy({required String byName, required DateTime at}) => SpecialOrder.fromFirestore(id, {
        ...toFirestore(),
        'status': SpecialOrderStatus.acknowledged.code,
        'acknowledgedByName': byName,
        'acknowledgedAt': Timestamp.fromDate(at),
      });

  /// yyyy-MM-dd dla [SpecialOrder.orderDate].
  static String dateKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Map<String, dynamic> toFirestore() => {
        'schemaVersion': schemaVersion,
        'kind': kind.code,
        'templateVersion': templateVersion,
        'place': place.code,
        'station': station,
        'number': number,
        'trainLabel': trainLabel,
        'orderDate': orderDate,
        'clauses': [for (final c in clauses) c.toMap()],
        'issuedByUid': issuedByUid,
        'issuedByName': issuedByName,
        'issuedAt': Timestamp.fromDate(issuedAt),
        'relayedByName': relayedByName,
        if (relayedAt != null) 'relayedAt': Timestamp.fromDate(relayedAt!),
        'recipientUid': recipientUid,
        'recipientName': recipientName,
        'status': status.code,
        if (acknowledgedAt != null) ...{
          'acknowledgedByName': acknowledgedByName,
          'acknowledgedAt': Timestamp.fromDate(acknowledgedAt!),
        },
        if (revokedAt != null) ...{
          'revokedByUid': revokedByUid,
          'revokedByName': revokedByName,
          'revokedAt': Timestamp.fromDate(revokedAt!),
          'revokeReason': revokeReason,
        },
      };

  factory SpecialOrder.fromFirestore(String id, Map<String, dynamic> data) => SpecialOrder(
        id: id,
        kind: SpecialOrderKindInfo.tryFromCode(data['kind'] as String?) ?? SpecialOrderKind.s,
        templateVersion: (data['templateVersion'] as num?)?.toInt() ?? 1,
        place: SpecialOrderPlaceInfo.fromCode(data['place'] as String?),
        station: data['station'] as String? ?? '',
        number: data['number'] as String? ?? '',
        trainLabel: data['trainLabel'] as String? ?? '',
        orderDate: data['orderDate'] as String? ?? '',
        clauses: [
          for (final c in (data['clauses'] as List? ?? const []))
            if (c is Map) SpecialOrderClause.fromMap(Map<String, dynamic>.from(c)),
        ],
        issuedByUid: data['issuedByUid'] as String? ?? '',
        issuedByName: data['issuedByName'] as String? ?? '',
        issuedAt: (data['issuedAt'] as Timestamp?)?.toDate() ?? DateTime.fromMillisecondsSinceEpoch(0),
        relayedByName: data['relayedByName'] as String? ?? '',
        relayedAt: (data['relayedAt'] as Timestamp?)?.toDate(),
        recipientUid: data['recipientUid'] as String? ?? '',
        recipientName: data['recipientName'] as String? ?? '',
        status: SpecialOrderStatusInfo.fromCode(data['status'] as String?),
        acknowledgedByName: data['acknowledgedByName'] as String? ?? '',
        acknowledgedAt: (data['acknowledgedAt'] as Timestamp?)?.toDate(),
        revokedByUid: data['revokedByUid'] as String? ?? '',
        revokedByName: data['revokedByName'] as String? ?? '',
        revokedAt: (data['revokedAt'] as Timestamp?)?.toDate(),
        revokeReason: data['revokeReason'] as String? ?? '',
      );
}

String _hhmm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

String _ddmmyyyy(String dateKey) {
  final parts = dateKey.split('-');
  return parts.length == 3 ? '${parts[2]}.${parts[1]}.${parts[0]}' : dateKey;
}

/// Pełna treść rozkazu jako linie tekstu, w układzie papierowego wzoru:
/// nagłówek, punkty pogrupowane działami, podpisy „Wydał / Przekazał /
/// Otrzymał". Jedno źródło dla ekranu maszynisty, tablicy dyspozytora i
/// kopiowania do schowka — żeby wszyscy patrzyli na ten sam tekst.
List<String> specialOrderLines(SpecialOrder order) {
  final lines = <String>[
    '${order.kind.label.toUpperCase()} nr ${order.number}',
    order.station.isEmpty ? order.place.code : '${order.place.code}, stacja ${order.station}',
    'dla pociągu ${order.trainLabel}, dnia ${_ddmmyyyy(order.orderDate)}',
    '',
  ];
  String? openSection;
  for (final clause in order.clauses) {
    if (clause.sectionTitle != openSection) {
      openSection = clause.sectionTitle;
      lines.add(clause.sectionTitle);
    }
    for (final (i, line) in clause.text.split('\n').indexed) {
      lines.add(i == 0 ? '  • $line' : '    $line');
    }
  }
  lines
    ..add('')
    ..add('Wydał: ${order.issuedByName}, godz. ${_hhmm(order.issuedAt)}');
  if (order.relayedByName.isNotEmpty) {
    final at = order.relayedAt;
    lines.add('Przekazał: ${order.relayedByName}${at == null ? '' : ', godz. ${_hhmm(at)}'}');
  }
  final ack = order.acknowledgedAt;
  lines.add(
    ack == null
        ? 'Otrzymał: ${order.recipientName} — czeka na potwierdzenie'
        : 'Otrzymał: ${order.acknowledgedByName}, godz. ${_hhmm(ack)}',
  );
  final revoked = order.revokedAt;
  if (revoked != null) {
    lines.add(
      'ODWOŁANY: ${order.revokedByName}, godz. ${_hhmm(revoked)}'
      '${order.revokeReason.isEmpty ? '' : ' — ${order.revokeReason}'}',
    );
  }
  return lines;
}

/// Podpowiedź numeru kolejnego rozkazu: o jeden większy od najwyższego numeru
/// liczbowego wśród rozkazów tego samego rodzaju i miejsca z danego dnia.
/// Tylko podpowiedź — numer nadaje wydający (prowadzi go też w książce
/// rozkazów), więc pole w formularzu zostaje edytowalne.
String suggestNextOrderNumber(
  Iterable<SpecialOrder> sameDayOrders, {
  required SpecialOrderKind kind,
  required SpecialOrderPlace place,
}) {
  var highest = 0;
  for (final o in sameDayOrders) {
    if (o.kind != kind || o.place != place) continue;
    final n = int.tryParse(o.number.trim());
    if (n != null && n > highest) highest = n;
  }
  return '${highest + 1}';
}
