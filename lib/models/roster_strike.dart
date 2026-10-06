/// Skreślenie osoby z płachty (np. urlop na żądanie zgłoszony w dniu
/// służby) — osoba zostaje widoczna (mniejszą czcionką, wyszarzona, z
/// adnotacją [code]) zamiast znikać bez śladu, a na jej miejsce instruktor
/// wpisuje kogoś innego (najczęściej maszynistę rezerwowego).
class RosterStrike {
  final String name;
  final String evidenceNumber;
  final String code; // np. 'HDK', 'NG', 'UW', 'DW' albo dowolny inny tekst

  const RosterStrike({
    required this.name,
    this.evidenceNumber = '',
    required this.code,
  });

  // Równość po wartości — potrzebna do porównywania [ReliefEntry] (patrz
  // komentarz tam), bo skreślenie jest częścią tożsamości wpisu.
  @override
  bool operator ==(Object other) =>
      other is RosterStrike &&
      other.name == name &&
      other.evidenceNumber == evidenceNumber &&
      other.code == code;

  @override
  int get hashCode => Object.hash(name, evidenceNumber, code);

  Map<String, dynamic> toMap() => {
    'name': name,
    'evidenceNumber': evidenceNumber,
    'code': code,
  };

  static RosterStrike? fromMap(Map<String, dynamic>? map) {
    if (map == null) return null;
    final name = map['name'] as String? ?? '';
    final code = map['code'] as String? ?? '';
    if (name.isEmpty && code.isEmpty) return null;
    return RosterStrike(
      name: name,
      evidenceNumber: map['evidenceNumber'] as String? ?? '',
      code: code,
    );
  }
}

/// Najczęściej używane adnotacje przy skreśleniu — podpowiedzi do wyboru
/// jednym dotknięciem; instruktor może zamiast nich wpisać dowolny własny
/// skrót.
const commonRosterStrikeCodes = ['HDK', 'NG', 'UW', 'DW'];
