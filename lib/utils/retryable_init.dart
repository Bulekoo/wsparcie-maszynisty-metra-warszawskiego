/// Jednorazowa inicjalizacja, którą wolno ponowić po niepowodzeniu.
///
/// Zwykła flaga `_initialized = true` ustawiana PRZED `await init()` była
/// pułapką: gdy init rzucił (np. przejściowy błąd kanału platformowego przy
/// zimnym starcie), flaga zostawała ustawiona, a każde kolejne wywołanie
/// pomijało inicjalizację i wołało wtyczkę bez niej — do restartu procesu,
/// bez żadnego komunikatu. Tu wynik jest zapamiętywany tylko po SUKCESIE;
/// równoległe wywołania w trakcie dzielą tę samą próbę, a po błędzie
/// następne wywołanie próbuje od nowa.
class RetryableInit {
  RetryableInit(this._action);

  final Future<void> Function() _action;
  Future<void>? _pending;

  /// Czy inicjalizacja zakończyła się już powodzeniem.
  bool get isDone => _done;
  bool _done = false;

  Future<void> run() {
    final pending = _pending;
    if (pending != null) return pending;
    return _pending = _start();
  }

  Future<void> _start() async {
    try {
      await _action();
      _done = true;
    } catch (_) {
      _pending = null;
      rethrow;
    }
  }
}
