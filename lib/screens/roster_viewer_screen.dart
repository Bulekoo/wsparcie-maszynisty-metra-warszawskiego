import 'package:flutter/material.dart';

import '../models/roster_entry.dart';

class RosterViewerScreen extends StatelessWidget {
  final RosterEntry entry;

  const RosterViewerScreen({super.key, required this.entry});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(entry.label),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: entry.isImage
          ? InteractiveViewer(
              minScale: 0.5,
              maxScale: 5,
              child: Center(
                child: Image.network(
                  entry.downloadUrl,
                  fit: BoxFit.contain,
                  loadingBuilder: (context, child, progress) {
                    if (progress == null) return child;
                    return const CircularProgressIndicator();
                  },
                  errorBuilder: (context, error, stackTrace) => const Text(
                    'Nie udało się wczytać zdjęcia',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ),
            )
          : Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.description, size: 64, color: Colors.white70),
                  const SizedBox(height: 16),
                  Text(entry.fileName, style: const TextStyle(color: Colors.white)),
                  const SizedBox(height: 8),
                  const Text(
                    'Ten typ pliku nie ma podglądu w aplikacji — pobierz go, aby otworzyć.',
                    style: TextStyle(color: Colors.white70),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
    );
  }
}
