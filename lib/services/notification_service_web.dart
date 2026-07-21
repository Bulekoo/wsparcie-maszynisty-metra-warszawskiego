import 'dart:js_interop';

/// Powiadomienie przeglądarki (Web Notification API) o kończącej się
/// autoryzacji. UWAGA: to nie jest prawdziwy push w tle — aplikacja nie ma
/// backendu/Cloud Functions, które mogłyby wysłać powiadomienie, gdy karta
/// przeglądarki jest zamknięta, więc działa tylko wtedy, gdy ktoś faktycznie
/// otworzy aplikację (wyzwalane przy starcie ekranu głównego).
Future<void> showAuthorizationExpiryNotification(String title, String body) async {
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

@JS('Notification')
extension type _Notification._(JSObject _) implements JSObject {
  external factory _Notification(JSString title, [_NotificationOptions options]);
  external static JSString get permission;
  external static JSPromise<JSString> requestPermission();
}

extension type _NotificationOptions._(JSObject _) implements JSObject {
  external factory _NotificationOptions({JSString? body});
}
