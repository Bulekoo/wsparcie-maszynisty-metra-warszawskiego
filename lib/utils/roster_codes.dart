/// Rozbija skrócony kod "obieg+pociąg" płachty (np. "01082" = obieg 01,
/// pociąg 082) na części — pierwsze 2 znaki to obieg, reszta to numer
/// pociągu. Tolerancyjne na krótsze/niepełne kody (przydatne np. przy
/// inicjowaniu pól edycji) — ścisłą walidację formatu (dokładnie 5 cyfr),
/// tam gdzie ma znaczenie, robi wywołujący (patrz start_shift_screen.dart).
String obiegPart(String obiegAndTrain) =>
    obiegAndTrain.length >= 2 ? obiegAndTrain.substring(0, 2) : obiegAndTrain;

String trainPart(String obiegAndTrain) =>
    obiegAndTrain.length > 2 ? obiegAndTrain.substring(2) : '';

/// Placeholder obiegu "do ręcznego uzupełnienia" — ten sam literał, który
/// zostawia generator płachty (patrz `resolveObiegForTeam`), żeby maszynista
/// i instruktor widzieli jedno, rozpoznawalne oznaczenie braku.
const String kObiegPlaceholder = 'XX';

/// Obieg to zawsze 2 znaki na płachcie (obiegów jest maks. 36) — jednocyfrowy
/// wpis ("1") dopełnia się zerem z przodu ("01"); pusty zostaje pusty.
String padObieg(String v) => v.isEmpty ? '' : v.padLeft(2, '0');

/// Pociąg to zawsze 3 cyfry — jedno- i dwucyfrowy wpis dopełnia się zerami
/// z przodu, żeby zachować format płachty XXYYY (obieg+pociąg); pusty
/// zostaje pusty.
String padTrain(String v) => v.isEmpty ? '' : v.padLeft(3, '0');

/// Skleja osobno wpisane pola obiegu i pociągu w kod płachty XXYYY —
/// dopełnia zerami, a PUSTY obieg przy wpisanym pociągu zastępuje
/// [kObiegPlaceholder]: bez tego '' + '123' dawało '123', które każdy odczyt
/// ([obiegPart]/[trainPart]) tnie sztywno po 2 znakach na obieg 12 i pociąg
/// 3 — maszynista widział cudzy obieg, a zatwierdzona płachta żądała powodu
/// "zmiany" pociągu 123→003.
String combineObiegTrain(String obieg, String train) {
  final o = padObieg(obieg.trim());
  final t = padTrain(train.trim());
  if (o.isEmpty && t.isEmpty) return '';
  return '${o.isEmpty ? kObiegPlaceholder : o}$t';
}

final RegExp _obiegToken = RegExp(r'^(\d{1,2}|XX)$', caseSensitive: false);
final RegExp _trainToken = RegExp(r'^\d{1,3}$');

/// Normalizuje wpis z JEDNEGO pola "Kod" (dialog obiegu i pociągu w
/// DutyRosterScreen) do kodu płachty. Przyjmuje: pusty wpis (kasuje kod),
/// sam obieg ('7' → '07', '07', 'XX'), pełny kod 5 znaków ('01082', 'XX082')
/// albo obieg i pociąg rozdzielone odstępem ('1 82' → '01082'). Zwraca null
/// dla wpisu niejednoznacznego lub błędnego — np. '1082' mógłby znaczyć
/// obieg 10/pociąg 82 albo obieg 01/pociąg 082, a sztywne cięcie po 2
/// znakach dawało maszyniście obieg 10 i pociąg 82 bez żadnego ostrzeżenia;
/// lepiej odrzucić i poprosić o poprawkę niż zgadywać.
String? normalizeObiegTrainInput(String raw) {
  final parts = raw.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '';
  if (parts.length == 2) {
    if (!_obiegToken.hasMatch(parts[0]) || !_trainToken.hasMatch(parts[1])) return null;
    return combineObiegTrain(parts[0].toUpperCase(), parts[1]);
  }
  if (parts.length > 2) return null;
  final v = parts[0].toUpperCase();
  if (_obiegToken.hasMatch(v)) return padObieg(v);
  if (v.length == 5 && _obiegToken.hasMatch(v.substring(0, 2)) && _trainToken.hasMatch(v.substring(2))) {
    return v;
  }
  return null;
}
