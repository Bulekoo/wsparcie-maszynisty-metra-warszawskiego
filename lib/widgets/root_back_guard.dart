import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Połyka systemowe „wstecz" (Android, przycisk wstecz przeglądarki), dopóki
/// [swallow] ma wartość true.
///
/// Po co: pełnoekranowy rozkaz szczególny ([IncomingSpecialOrderGate]) leży
/// NAD nawigatorem, więc „wstecz" cofałoby ekran POD rozkazem — maszynista,
/// chcąc odruchowo zamknąć rozkaz, po cichu zamknąłby zegar punktualności,
/// którego w tej chwili nawet nie widzi. Rozkaz zamyka się wyłącznie
/// własnymi przyciskami.
///
/// Musi stać NAD [MaterialApp]: obserwatorzy WidgetsBinding są pytani o
/// „wstecz" w kolejności rejestracji (WidgetsBinding.handlePopRoute), a ten
/// widget rejestruje się w initState, czyli przed obserwatorem, którego
/// MaterialApp używa do cofania nawigatora. „Przewidujący" gest wstecz z
/// Androida 16 idzie inną drogą — dlatego aplikacja wyłącza go w
/// AndroidManifest.xml (enableOnBackInvokedCallback="false").
class RootBackGuard extends StatefulWidget {
  final ValueListenable<bool> swallow;
  final Widget child;

  const RootBackGuard({super.key, required this.swallow, required this.child});

  @override
  State<RootBackGuard> createState() => _RootBackGuardState();
}

class _RootBackGuardState extends State<RootBackGuard>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // true = „obsłużone": nikt dalej (nawigator) już tego nie dostanie.
  @override
  Future<bool> didPopRoute() async => widget.swallow.value;

  @override
  Widget build(BuildContext context) => widget.child;
}
