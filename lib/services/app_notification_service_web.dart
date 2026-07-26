import 'dart:js_interop';

/// Web Notification API nie wymaga osobnej inicjalizacji — zgoda jest
/// pytana przy pierwszym realnym powiadomieniu (patrz [showNotification]).
Future<void> initNotifications() async {}

/// Powiadomienie przeglądarki. UWAGA: to nie jest prawdziwy push w tle —
/// aplikacja nie ma backendu/Cloud Functions, które mogłyby wysłać
/// powiadomienie, gdy karta przeglądarki jest zamknięta, więc działa tylko
/// wtedy, gdy ktoś faktycznie ma otwartą aplikację.
Future<void> showNotification(String title, String body) async {
  try {
    var permission = _Notification.permission.toDart;
    if (permission == 'default') {
      final result = await _Notification.requestPermission().toDart;
      permission = result.toDart;
    }
    if (permission != 'granted') return;
    _Notification(title.toJS, _NotificationOptions(body: body.toJS));
  } catch (_) {
    // Przeglądarka bez wsparcia dla Notification API — pomijamy po cichu.
  }
}

/// Web Notification API nie ma żadnego odpowiednika zaplanowanego
/// powiadomienia — ShiftReminderScheduler na webie zamiast tego robi doraźne
/// sprawdzenie progu przy każdym wejściu na ekran (patrz komentarz w tamtym
/// serwisie), więc tu jest to celowo no-opem.
Future<void> scheduleNotification(
  int id,
  String title,
  String body,
  DateTime at,
) async {}

Future<void> cancelScheduledNotification(int id) async {}

@JS('Notification')
extension type _Notification._(JSObject _) implements JSObject {
  external factory _Notification(
    JSString title, [
    _NotificationOptions options,
  ]);
  external static JSString get permission;
  external static JSPromise<JSString> requestPermission();
}

extension type _NotificationOptions._(JSObject _) implements JSObject {
  external factory _NotificationOptions({JSString? body});
}
