import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/line_closure.dart';
import '../services/line_closure_sync_service.dart';

/// Aktywne zamknięcia odcinków linii, którą aktualnie obsługuje ta osoba —
/// na żywo, żeby baner na ekranie głównym reagował natychmiast na
/// zgłoszenie/zakończenie przez instruktora.
class LineClosureProvider extends ChangeNotifier {
  final _sync = LineClosureSyncService();

  StreamSubscription<List<LineClosure>>? _sub;
  String? _watchedLine;
  List<LineClosure> activeClosures = const [];

  void watchLine(String? line) {
    if (line == _watchedLine) return;
    _sub?.cancel();
    _sub = null;
    _watchedLine = line;
    activeClosures = const [];
    if (line == null) {
      notifyListeners();
      return;
    }
    _sub = _sync.watchActiveForLine(line).listen((closures) {
      activeClosures = closures;
      notifyListeners();
    });
    notifyListeners();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
