import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/line_speed_restriction.dart';
import '../services/line_speed_restriction_sync_service.dart';

/// Aktywne (potwierdzone) ograniczenia prędkości linii, którą aktualnie
/// obsługuje ta osoba — na żywo, żeby baner na ekranie głównym i
/// powiadomienie w zegarze punktualności reagowały natychmiast na
/// potwierdzenie/zakończenie przez instruktora.
class LineSpeedRestrictionProvider extends ChangeNotifier {
  final _sync = LineSpeedRestrictionSyncService();

  StreamSubscription<List<LineSpeedRestriction>>? _sub;
  String? _watchedLine;
  List<LineSpeedRestriction> activeRestrictions = const [];

  void watchLine(String? line) {
    if (line == _watchedLine) return;
    _sub?.cancel();
    _sub = null;
    _watchedLine = line;
    activeRestrictions = const [];
    if (line == null) {
      notifyListeners();
      return;
    }
    _sub = _sync.watchActiveForLine(line).listen((restrictions) {
      activeRestrictions = restrictions;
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
