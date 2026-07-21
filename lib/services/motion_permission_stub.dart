/// Domyślna implementacja (mobile/desktop natywny) — systemowe uprawnienia
/// do czujników ruchu obsługuje tam platforma, nie przeglądarka.
Future<bool> requestMotionPermission() async => true;
