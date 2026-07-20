import 'package:flutter/material.dart';

/// Placeholder: docelowo przegląd zgłoszeń usterek/incydentów od wszystkich
/// maszynistów. Wymaga przeniesienia zgłoszeń z lokalnego SQLite do Firestore,
/// żeby były widoczne dla instruktora/administratora na innym urządzeniu.
class InstructorReportsScreen extends StatelessWidget {
  const InstructorReportsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Zgłoszenia maszynistów')),
      body: const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Wkrótce: podgląd zgłoszeń usterek i incydentów od wszystkich '
            'maszynistów. Wymaga przeniesienia zgłoszeń do współdzielonej bazy.',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}
