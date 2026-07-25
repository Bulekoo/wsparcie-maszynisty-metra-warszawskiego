import 'package:flutter_local_notifications/flutter_local_notifications.dart';

final _plugin = FlutterLocalNotificationsPlugin();
bool _initialized = false;

Future<void> initNotifications() async {
  if (_initialized) return;
  _initialized = true;
  const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
  const darwinSettings = DarwinInitializationSettings(
    requestAlertPermission: true,
    requestBadgePermission: false,
    requestSoundPermission: true,
  );
  await _plugin.initialize(
    const InitializationSettings(android: androidSettings, iOS: darwinSettings),
  );
  await _plugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >()
      ?.requestNotificationsPermission();
}

const _details = NotificationDetails(
  android: AndroidNotificationDetails(
    'maszynistownik_alerts',
    'Powiadomienia Maszynistownika',
    channelDescription:
        'Wygasające autoryzacje i ograniczenia prędkości na linii',
    importance: Importance.high,
    priority: Priority.high,
  ),
  iOS: DarwinNotificationDetails(),
);

Future<void> showNotification(String title, String body) async {
  await initNotifications();
  await _plugin.show(
    DateTime.now().millisecondsSinceEpoch.remainder(100000),
    title,
    body,
    _details,
  );
}
