import 'package:url_launcher/url_launcher.dart';

/// Wspólna ścieżka otwierania telefonu / SMS-a / przeglądarki z aplikacji.
///
/// Dlaczego nie `canLaunchUrl` przed `launchUrl`: na Androidzie 11+ (API 30)
/// `canLaunchUrl` opiera się na widoczności pakietów i bez wpisów `<queries>`
/// w AndroidManifest.xml zwraca false nawet gdy dialer/przeglądarka są
/// zainstalowane — przycisk wtedy "po cichu" nic nie robi. Wpisy w manifeście
/// są dodane, ale url_launcher i tak zaleca po prostu wywołać `launchUrl`
/// i obsłużyć porażkę (false albo wyjątek), bo to jedyna wiarygodna odpowiedź.
/// Ekrany używają tej funkcji i pokazują snackbar, gdy zwróci false.
Future<bool> launchExternal(
  Uri uri, {
  LaunchMode mode = LaunchMode.platformDefault,
  Future<bool> Function(Uri uri, {LaunchMode mode}) launcher = launchUrl,
}) async {
  try {
    return await launcher(uri, mode: mode);
  } catch (_) {
    // PlatformException (brak aplikacji obsługującej schemat, odmowa
    // systemu) — dla użytkownika to ta sama porażka co zwrócone false.
    return false;
  }
}

/// `tel:` do numeru ze spisu telefonów (patrz [contactPhoneE164]).
Uri contactTelUri(String mobile) => Uri.parse('tel:${contactPhoneE164(mobile)}');

/// `sms:` do numeru ze spisu telefonów (patrz [contactPhoneE164]).
Uri contactSmsUri(String mobile) => Uri.parse('sms:${contactPhoneE164(mobile)}');

/// Numer w formacie E.164 (+48XXXXXXXXX) z numeru ze spisu.
///
/// Spis trzyma 9 cyfr bez prefiksu kraju (patrz Contact.mobile), ale wpisy
/// z OCR płachty albo ręczne poprawki zdarzają się ze spacjami, myślnikami
/// lub już z prefiksem +48/0048. Doklejanie "+48" w ciemno dawałoby wtedy
/// "+48+48…" albo "+480048…", a dialer po cichu wybrałby zły numer — dlatego
/// prefiks jest dodawany dopiero po sprowadzeniu numeru do samych cyfr.
/// Numer, który nie wygląda na polski (inna długość), zostaje bez prefiksu —
/// lepiej pokazać go w dialerze tak jak jest, niż "naprawić" na siłę.
String contactPhoneE164(String raw) {
  var digits = raw.replaceAll(RegExp(r'\D'), '');
  if (digits.length == 13 && digits.startsWith('0048')) {
    digits = digits.substring(4);
  } else if (digits.length == 11 && digits.startsWith('48')) {
    digits = digits.substring(2);
  }
  return digits.length == 9 ? '+48$digits' : digits;
}
