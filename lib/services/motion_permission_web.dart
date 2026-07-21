import 'dart:js_interop';

/// Na iOS Safari (i przeglądarkach opartych na WebKit) dostęp do akcelerometru
/// wymaga jawnej zgody użytkownika przez `DeviceMotionEvent.requestPermission()`,
/// wywołanej w bezpośredniej reakcji na jego gest — inaczej przeglądarka po
/// cichu nie dostarczy żadnych zdarzeń z czujnika. Inne przeglądarki (Chrome,
/// Firefox) nie mają tej metody, więc próba jej wywołania po prostu się nie
/// powiedzie i traktujemy to jako "nie ma czego prosić".
Future<bool> requestMotionPermission() async {
  try {
    final promise = _DeviceMotionEvent.requestPermission();
    final result = await promise.toDart;
    return result.toDart == 'granted';
  } catch (_) {
    return true;
  }
}

@JS('DeviceMotionEvent')
extension type _DeviceMotionEvent._(JSObject _) implements JSObject {
  external static JSPromise<JSString> requestPermission();
}
