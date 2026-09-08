import '../models/contact.dart';

const _diacriticsMap = {
  'ą': 'a', 'ć': 'c', 'ę': 'e', 'ł': 'l', 'ń': 'n', 'ó': 'o', 'ś': 's', 'ź': 'z', 'ż': 'z',
};

/// Do porównań: małe litery, bez polskich znaków diakrytycznych — żeby
/// "Lukasz" i "Łukasz" liczyły się jako to samo (OCR bywa niekonsekwentny
/// akurat co do ogonków), zamiast fałszywie zgłaszać to jako niezgodność.
/// Współdzielone między importem płachty i grafiku (patrz
/// roster_photo_import_screen.dart / grafik_photo_import_screen.dart) — obie
/// mają ten sam problem: OCR nazwisk z tego samego typu tabeli.
String normalizeName(String s) {
  final lower = s.toLowerCase().trim();
  final buffer = StringBuffer();
  for (final rune in lower.runes) {
    final ch = String.fromCharCode(rune);
    buffer.write(_diacriticsMap[ch] ?? ch);
  }
  return buffer.toString();
}

Set<String> nameTokens(String s) =>
    normalizeName(s).split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toSet();

/// Odległość edycyjna (Levenshteina) — do wyłapania nazwisk różniących się
/// jedną-dwiema literami, typowego błędu OCR (np. "Domoradzki" zamiast
/// "Gomoradzki").
int levenshtein(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  var curr = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    curr[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      curr[j] = [curr[j - 1] + 1, prev[j] + 1, prev[j - 1] + cost].reduce((x, y) => x < y ? x : y);
    }
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[b.length];
}

/// Szuka osoby o (zwykle) takim samym imieniu i podobnym (dopuszczalnie też
/// identycznym) nazwisku — dopasowanie "po nazwisku", niezależnie od tego,
/// co (jeśli cokolwiek) odczytano jako numer ewidencyjny. Zwraca dopasowanie
/// tylko, jeśli jest jednoznaczne (dokładnie jedna najlepsza kandydatura) —
/// przy niejasności lepiej nic nie zgadywać.
///
/// Płachta/grafik czasem skraca imię do samej pierwszej litery (np. przy
/// długim podwójnym nazwisku, żeby się zmieściło) — "Modzelewska-Skoczek I."
/// — jednoliterowe "imię" dopasowuje po PIERWSZEJ LITERZE prawdziwego
/// imienia zamiast wymagać pełnej zgodności — a jeśli to nie rozstrzyga
/// jednoznacznie (dwie osoby o tym samym nazwisku i tej samej pierwszej
/// literze imienia), wciąż zostaje `null`.
({Contact contact, int distance})? fuzzyNameMatch(String ocrName, List<Contact> contacts) {
  final tokens = normalizeName(ocrName).split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
  if (tokens.length < 2) return null;
  final ocrFirstNameRaw = tokens.last.replaceAll('.', '');
  final isInitialOnly = ocrFirstNameRaw.length == 1;
  final ocrLastName = tokens.sublist(0, tokens.length - 1).join(' ');

  Contact? best;
  var bestDistance = 1 << 30;
  var ambiguous = false;
  for (final c in contacts) {
    final contactFirstName = normalizeName(c.firstName);
    final firstNameMatches = isInitialOnly
        ? contactFirstName.startsWith(ocrFirstNameRaw)
        : contactFirstName == ocrFirstNameRaw;
    if (!firstNameMatches) continue;
    final distance = levenshtein(ocrLastName, normalizeName(c.lastName));
    final maxAllowed = ocrLastName.length <= 4 ? 1 : 2;
    if (distance > maxAllowed) continue;
    if (distance < bestDistance) {
      bestDistance = distance;
      best = c;
      ambiguous = false;
    } else if (distance == bestDistance) {
      ambiguous = true;
    }
  }
  if (ambiguous || best == null) return null;
  return (contact: best, distance: bestDistance);
}
