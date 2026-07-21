import 'package:cloud_firestore/cloud_firestore.dart';

/// Konta zakładane przez administratora z listy kontaktów logują się
/// numerem służbowym, a nie prawdziwym e-mailem. Firebase Auth wymaga
/// jednak adresu e-mail, więc pod spodem używamy pseudo-adresu w tej
/// domenie — nigdy nie jest on nigdzie wysyłany, służy tylko jako
/// identyfikator konta, dopóki właściciel nie doda i nie potwierdzi
/// prawdziwego maila (patrz AddRecoveryEmailScreen).
const pseudoEmailDomain = 'maszynista.local';

String pseudoEmailForServiceNumber(String serviceNumber) => '$serviceNumber@$pseudoEmailDomain';

bool looksLikeServiceNumber(String input) => RegExp(r'^\d{3,6}$').hasMatch(input);

/// Zamienia to, co użytkownik wpisał w polu logowania, na identyfikator do
/// przekazania Firebase Auth: prawdziwy e-mail zostaje bez zmian. Numer
/// służbowy sprawdzamy w kolekcji `login_lookup` (aktualny e-mail konta —
/// może się zmienić po potwierdzeniu prawdziwego maila), a jeśli nie ma tam
/// jeszcze wpisu, wracamy do domyślnego pseudo-adresu.
Future<String> resolveLoginIdentifier(String input) async {
  final trimmed = input.trim();
  if (!looksLikeServiceNumber(trimmed)) return trimmed;
  try {
    final doc = await FirebaseFirestore.instance.collection('login_lookup').doc(trimmed).get();
    final email = doc.data()?['email'] as String?;
    if (email != null && email.isNotEmpty) return email;
  } catch (_) {
    // Brak sieci albo brak wpisu — wracamy do domyślnego wzorca poniżej.
  }
  return pseudoEmailForServiceNumber(trimmed);
}
