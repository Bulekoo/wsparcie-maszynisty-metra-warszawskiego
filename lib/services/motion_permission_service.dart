import 'motion_permission_stub.dart' if (dart.library.js_interop) 'motion_permission_web.dart' as impl;

/// Zapytanie o zgodę na użycie akcelerometru, wymagane przez niektóre
/// przeglądarki (Safari na iOS) przed uruchomieniem [MotionDetectionService]
/// na wersji webowej aplikacji. Musi być wywołane synchronicznie w reakcji
/// na gest użytkownika (np. dotknięcie przełącznika), zanim wykonamy
/// jakiekolwiek `await` — inaczej przeglądarka odrzuci prośbę jako
/// niepochodzącą z gestu.
class MotionPermissionService {
  Future<bool> requestIfNeeded() => impl.requestMotionPermission();
}
