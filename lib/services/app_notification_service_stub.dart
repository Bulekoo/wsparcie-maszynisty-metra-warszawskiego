import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../utils/retryable_init.dart';

final _plugin = FlutterLocalNotificationsPlugin();
// Nie zwykła flaga: nieudana inicjalizacja wtyczki (błąd kanału przy zimnym
// starcie) ma być ponowiona przy następnym show/schedule, a nie trwale i
// niewidocznie wyłączać przypomnienia do restartu — patrz RetryableInit.
final _init = RetryableInit(_doInitNotifications);
bool _tzInitialized = false;

/// Aplikacja obsługuje wyłącznie Warszawskie Metro — strefa czasowa jest
/// więc na stałe "Europe/Warsaw", bez wykrywania strefy urządzenia.
void _ensureTimezone() {
  if (_tzInitialized) return;
  _tzInitialized = true;
  tz_data.initializeTimeZones();
  tz.setLocalLocation(tz.getLocation('Europe/Warsaw'));
}

Future<void> initNotifications() => _init.run();

Future<void> _doInitNotifications() async {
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

/// Prawdziwe zaplanowane powiadomienie (dostarczane przez OS nawet gdy
/// aplikacja jest zamknięta) — używane przez ShiftReminderScheduler.
/// [id] powinno być stałe dla danego "slotu" przypomnienia, żeby kolejne
/// wywołania mogły je bezpiecznie nadpisać/skasować (patrz [cancelScheduled]).
Future<void> scheduleNotification(
  int id,
  String title,
  String body,
  DateTime at,
) async {
  await initNotifications();
  _ensureTimezone();
  await _plugin.zonedSchedule(
    id,
    title,
    body,
    tz.TZDateTime.from(at, tz.local),
    _details,
    // inexactAllowWhileIdle nie wymaga uprawnienia SCHEDULE_EXACT_ALARM
    // (Android 12+) — dopuszczalne kilkuminutowe opóźnienie jest bez
    // znaczenia dla przypomnień liczonych w godzinach.
    androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
  );
}

Future<void> cancelScheduledNotification(int id) async {
  await _plugin.cancel(id);
}
