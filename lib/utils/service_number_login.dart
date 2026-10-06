import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuthException;

/// Konta zakładane przez administratora z listy kontaktów logują się
/// numerem służbowym, a nie prawdziwym e-mailem. Firebase Auth wymaga
/// jednak adresu e-mail, więc pod spodem używamy pseudo-adresu w tej
/// domenie — nigdy nie jest on nigdzie wysyłany, służy tylko jako
/// identyfikator konta, dopóki właściciel nie doda i nie potwierdzi
/// prawdziwego maila (patrz AddRecoveryEmailScreen).
const pseudoEmailDomain = 'maszynista.local';

String pseudoEmailForServiceNumber(String serviceNumber) => '$serviceNumber@$pseudoEmailDomain';

bool looksLikeServiceNumber(String input) => RegExp(r'^\d{3,6}$').hasMatch(input);

/// Adresy, pod którymi Firebase Auth może znać konto o tym numerze
/// służbowym, w kolejności prób: aktualny e-mail z `login_lookup` (albo
/// domyślny pseudo-adres, gdy wpisu nie ma), a po nim `pendingEmail` —
/// prawdziwy adres zapisany w AuthService.addRecoveryEmail, który Firebase
/// zrobi adresem konta dopiero, gdy właściciel kliknie link. Kliknięcie
/// linku unieważnia sesje („major account change”), więc następne logowanie
/// numerem służbowym trafia tu ZANIM aplikacja zdąży przepisać `email` w
/// `login_lookup` (to robi dopiero _loadAppUser po udanym logowaniu) —
/// bez drugiego kandydata maszynista z dobrym hasłem widział „nieprawidłowy
/// login lub hasło” i nie miał jak się dowiedzieć, że ma wpisać e-mail.
List<String> loginCandidatesFromLookup(String serviceNumber, Map<String, dynamic>? lookup) {
  final current = lookup?['email'] as String?;
  final pending = lookup?['pendingEmail'] as String?;
  final candidates = <String>[
    if (current != null && current.isNotEmpty) current else pseudoEmailForServiceNumber(serviceNumber),
  ];
  if (pending != null && pending.isNotEmpty && !candidates.contains(pending)) {
    candidates.add(pending);
  }
  return candidates;
}

/// Zamienia to, co użytkownik wpisał w polu logowania, na identyfikatory do
/// przekazania Firebase Auth (patrz signInFirstMatching): prawdziwy e-mail
/// zostaje bez zmian (jeden kandydat). Numer służbowy sprawdzamy w kolekcji
/// `login_lookup` — patrz loginCandidatesFromLookup.
Future<List<String>> resolveLoginIdentifiers(String input, {FirebaseFirestore? firestore}) async {
  final trimmed = input.trim();
  if (!looksLikeServiceNumber(trimmed)) return [trimmed];
  Map<String, dynamic>? lookup;
  try {
    final doc =
        await (firestore ?? FirebaseFirestore.instance).collection('login_lookup').doc(trimmed).get();
    lookup = doc.data();
  } catch (_) {
    // Brak sieci albo brak wpisu — zostaje domyślny pseudo-adres.
  }
  return loginCandidatesFromLookup(trimmed, lookup);
}

/// Kody Firebase Auth mówiące „ten adres z tym hasłem nie pasuje” — tylko
/// przy nich ma sens spróbować kolejnego kandydata. Błąd sieci, blokada
/// konta czy zbyt wiele prób dotyczą każdego adresu tak samo, więc je
/// przepuszczamy od razu, bez mnożenia nieudanych prób.
const _wrongIdentifierCodes = {
  'user-not-found',
  'invalid-credential',
  'wrong-password',
  'invalid-email',
  'INVALID_LOGIN_CREDENTIALS',
};

/// Próbuje [attempt] kolejno dla każdego identyfikatora i zwraca pierwszy
/// udany wynik. Gdy wszystkie odpadną, rzuca błąd OSTATNIEJ próby — dla
/// jednego kandydata zachowanie jest dokładnie takie jak bez tej funkcji.
Future<T> signInFirstMatching<T>(
  List<String> identifiers,
  Future<T> Function(String identifier) attempt,
) async {
  assert(identifiers.isNotEmpty);
  Object? lastError;
  StackTrace? lastStack;
  for (final identifier in identifiers) {
    try {
      return await attempt(identifier);
    } on FirebaseAuthException catch (e, st) {
      if (!_wrongIdentifierCodes.contains(e.code)) rethrow;
      lastError = e;
      lastStack = st;
    }
  }
  Error.throwWithStackTrace(lastError!, lastStack!);
}
