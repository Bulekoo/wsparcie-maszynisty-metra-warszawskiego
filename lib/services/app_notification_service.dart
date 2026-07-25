import 'app_notification_service_stub.dart'
    if (dart.library.js_interop) 'app_notification_service_web.dart'
    as impl;

/// Powiadomienie o kończącej się autoryzacji albo o zbliżającym się
/// ograniczeniu prędkości. Na web to Web Notification API (patrz
/// app_notification_service_web.dart — ograniczenie: brak backendu, więc
/// nie jest to prawdziwy push w tle, działa tylko przy otwartej apce). Na
/// iOS/Androidzie prawdziwe powiadomienie lokalne przez
/// flutter_local_notifications (patrz app_notification_service_stub.dart).
class AppNotificationService {
  /// Wywoływane raz przy starcie apki (patrz main.dart) — na web nic nie
  /// robi, na natywnych platformach inicjalizuje wtyczkę i prosi o zgodę.
  static Future<void> init() => impl.initNotifications();

  Future<void> show({required String title, required String body}) =>
      impl.showNotification(title, body);
}
