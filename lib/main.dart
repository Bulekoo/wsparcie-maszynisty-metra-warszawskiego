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
import 'screens/auth_gate.dart';
import 'services/app_notification_service.dart';
import 'services/sync_outbox_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  try {
    await SeedData.seedIfEmpty();
  } catch (e, st) {
    // Zasiewanie lokalnej bazy (rozkłady, checklisty) może się nie udać z
    // przyczyn poza kontrolą appki (np. przeglądarka bez wsparcia dla
    // service workera, którego wymaga sqflite-web, albo uszkodzony
    // lokalny storage) — bez tego catch, niezłapany wyjątek tutaj zabijał
    // CAŁY start appki (runApp nigdy się nie wykonywał, sam ekran logowania
    // się nie pokazywał), zamiast tylko funkcji zależnych od rozkładu.
    debugPrint('SeedData.seedIfEmpty nie powiodło się: $e\n$st');
  }
  unawaited(WakelockPlus.enable());
  unawaited(AppNotificationService.init());
  runApp(const MaszynistaApp());
}

class MaszynistaApp extends StatefulWidget {
  const MaszynistaApp({super.key});

  @override
  State<MaszynistaApp> createState() => _MaszynistaAppState();
}

class _MaszynistaAppState extends State<MaszynistaApp> with WidgetsBindingObserver {
  final _outbox = SyncOutboxService();
  Timer? _flushTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Bezpiecznik okresowy — powrót na pierwszy plan ([didChangeAppLifecycleState]
    // poniżej) jest głównym wyzwalaczem, ale appka może też po prostu zostać
    // otwarta cały czas na pierwszym planie w trakcie odzyskiwania zasięgu.
    _flushTimer = Timer.periodic(const Duration(minutes: 2), (_) => unawaited(_outbox.flush()));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_outbox.flush());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flushTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProvider(create: (_) => DirectoryProvider()),
        ChangeNotifierProvider(create: (_) => ScheduleProvider()..loadLines()),
        ChangeNotifierProvider(
          create: (_) => IncidentProvider()..loadIncidents(),
        ),
        ChangeNotifierProvider(
          create: (_) => ChecklistProvider()..loadChecklists(),
        ),
        ChangeNotifierProvider(create: (_) => RosterProvider()),
        ChangeNotifierProvider(create: (_) => ShiftProvider()),
        ChangeNotifierProvider(create: (_) => LineSpeedRestrictionProvider()),
        ChangeNotifierProvider(create: (_) => LineClosureProvider()),
      ],
      child: MaterialApp(
        title: 'Maszynista Metra',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorSchemeSeed: const Color(0xFF00539F),
          brightness: Brightness.dark,
          useMaterial3: true,
        ),
        home: const AuthGate(),
      ),
    );
  }
}
