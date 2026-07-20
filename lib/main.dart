import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'data/seed_data.dart';
import 'providers/checklist_provider.dart';
import 'providers/incident_provider.dart';
import 'providers/schedule_provider.dart';
import 'screens/home_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SeedData.seedIfEmpty();
  runApp(const MaszynistaApp());
}

class MaszynistaApp extends StatelessWidget {
  const MaszynistaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ScheduleProvider()..loadLines()),
        ChangeNotifierProvider(create: (_) => IncidentProvider()..loadIncidents()),
        ChangeNotifierProvider(create: (_) => ChecklistProvider()..loadChecklists()),
      ],
      child: MaterialApp(
        title: 'Maszynista Metra',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorSchemeSeed: const Color(0xFF00539F),
          brightness: Brightness.dark,
          useMaterial3: true,
        ),
        home: const HomeScreen(),
      ),
    );
  }
}
