import 'notification_service_stub.dart' if (dart.library.js_interop) 'notification_service_web.dart' as impl;

/// Powiadomienie o kończącej się autoryzacji — patrz
/// notification_service_web.dart co do ograniczeń (brak backendu, więc nie
/// jest to prawdziwy push w tle, tylko powiadomienie przy otwarciu apki).
class AuthorizationNotificationService {
  Future<void> showExpiryWarning({required String title, required String body}) =>
      impl.showAuthorizationExpiryNotification(title, body);
}
