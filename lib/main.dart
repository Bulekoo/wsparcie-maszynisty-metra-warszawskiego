import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'data/seed_data.dart';
import 'firebase_options.dart';
import 'providers/auth_provider.dart';
import 'providers/checklist_provider.dart';
import 'providers/directory_provider.dart';
import 'providers/incident_provider.dart';
import 'providers/line_closure_provider.dart';
import 'providers/line_speed_restriction_provider.dart';
import 'providers/roster_provider.dart';
import 'providers/schedule_provider.dart';
import 'providers/shift_provider.dart';
import 'providers/special_order_provider.dart';
import 'screens/auth_gate.dart';
import 'services/app_notification_service.dart';
import 'services/sync_outbox_service.dart';
import 'widgets/incoming_special_order_gate.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  try {
    // Timeout, nie tylko catch: zaobserwowany w praktyce przypadek to nie
    // wyjątek, tylko ZAWIESZENIE bez końca — uszkodzony/zablokowany
    // IndexedDB service workera sqflite-web (sqflite_sw.js) z poprzedniej
    // wizyty potrafi sprawić, że otwarcie bazy nigdy się nie kończy ani nie
    // rzuca błędu, więc samo try/catch by tu nie pomogło (biały ekran bez
    // żadnego komunikatu w konsoli — dokładnie ten objaw). Bez limitu czasu
    // runApp nigdy by się nie wykonał, sam ekran logowania by się nie
    // pokazał, zamiast tylko funkcji zależnych od rozkładu.
    await SeedData.seedIfEmpty().timeout(const Duration(seconds: 12));
  } catch (e, st) {
    debugPrint('SeedData.seedIfEmpty nie powiodło się (albo przekroczyło czas): $e\n$st');
  }
  unawaited(WakelockPlus.enable());
  // Błąd inicjalizacji wtyczki ma zostać w logu, a nie zniknąć jako
  // nieobsłużony wyjątek strefy; sama inicjalizacja zostanie ponowiona przy
  // pierwszym powiadomieniu (patrz app_notification_service_stub.dart).
  unawaited(AppNotificationService.init().onError((e, st) {
    debugPrint('Inicjalizacja powiadomień nie powiodła się: $e\n$st');
  }));
  runApp(const MaszynistaApp());
}

class MaszynistaApp extends StatefulWidget {
  const MaszynistaApp({super.key});

  @override
  State<MaszynistaApp> createState() => _MaszynistaAppState();
}

class _MaszynistaAppState extends State<MaszynistaApp> with WidgetsBindingObserver {
  final _outbox = SyncOutboxService();
  // Trzymany tu (a nie tworzony w `create:`), żeby powrót na pierwszy plan i
  // bezpiecznik okresowy mogły ponowić wypchnięcie zgłoszeń zapisanych
  // offline — to samo, co robimy z kolejką _outbox.
  final _incidents = IncidentProvider();
  Timer? _flushTimer;

  // true, gdy pełnoekranowy rozkaz szczególny (albo informacja o jego
  // odwołaniu) przykrywa aplikację — ustawia to IncomingSpecialOrderGate.
  // Patrz [didPopRoute].
  final _specialOrderCovering = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Bezpiecznik okresowy — powrót na pierwszy plan ([didChangeAppLifecycleState]
    // poniżej) jest głównym wyzwalaczem, ale appka może też po prostu zostać
    // otwarta cały czas na pierwszym planie w trakcie odzyskiwania zasięgu.
    _flushTimer = Timer.periodic(const Duration(minutes: 2), (_) {
      unawaited(_outbox.flush());
      unawaited(_incidents.retryPending());
    });
    unawaited(_incidents.loadIncidents());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_outbox.flush());
      unawaited(_incidents.retryPending());
    }
  }

  /// Systemowe „wstecz" (Android, przycisk wstecz przeglądarki) przy
  /// pełnoekranowym rozkazie szczególnym cofałoby ekran POD rozkazem —
  /// maszynista, chcąc odruchowo zamknąć rozkaz, po cichu zamknąłby zegar
  /// punktualności, którego w tej chwili nawet nie widzi. Rozkaz leży nad
  /// nawigatorem, więc sam tego nie przechwyci; ten obserwator jest
  /// zarejestrowany w initState, czyli PRZED obserwatorem nawigatora, i
  /// dostaje „wstecz" jako pierwszy. Zwrócenie true = obsłużone (połknięte);
  /// rozkaz zamyka się wyłącznie własnymi przyciskami.
  @override
  Future<bool> didPopRoute() async => _specialOrderCovering.value;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flushTimer?.cancel();
    _incidents.dispose();
    _specialOrderCovering.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProvider(create: (_) => DirectoryProvider()),
        ChangeNotifierProvider(create: (_) => ScheduleProvider()..loadLines()),
        ChangeNotifierProvider<IncidentProvider>.value(value: _incidents),
        ChangeNotifierProvider(
          create: (_) => ChecklistProvider()..loadChecklists(),
        ),
        ChangeNotifierProvider(create: (_) => RosterProvider()),
        ChangeNotifierProvider(create: (_) => ShiftProvider()),
        ChangeNotifierProvider(create: (_) => LineSpeedRestrictionProvider()),
        ChangeNotifierProvider(create: (_) => LineClosureProvider()),
        // Rozkazy szczególne adresowane do zalogowanego: nasłuch rusza od
        // razu po zalogowaniu (lazy: false), a nie dopiero, gdy ktoś otworzy
        // listę — rozkaz ma wyskoczyć nad dowolnym ekranem. Wylogowanie i
        // zmiana konta przepinają nasłuch przez bindUser.
        ChangeNotifierProxyProvider<AuthProvider, SpecialOrderProvider>(
          lazy: false,
          create: (_) => SpecialOrderProvider(),
          update: (_, auth, orders) => orders!..bindUser(auth.appUser),
        ),
      ],
      child: MaterialApp(
        title: 'Maszynista Metra',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorSchemeSeed: const Color(0xFF00539F),
          brightness: Brightness.dark,
          useMaterial3: true,
        ),
        // Nad nawigatorem: przychodzący rozkaz szczególny ma przykryć KAŻDY
        // ekran (także zegar punktualności i okna dialogowe), a pasek
        // odłożonego rozkazu ma być widoczny wszędzie.
        builder: (context, child) => IncomingSpecialOrderGate(
          child: child ?? const SizedBox.shrink(),
        ),
        home: const AuthGate(),
      ),
    );
  }
}
