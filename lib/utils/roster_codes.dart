/// Rozbija skrócony kod "obieg+pociąg" płachty (np. "01082" = obieg 01,
/// pociąg 082) na części — pierwsze 2 znaki to obieg, reszta to numer
/// pociągu. Tolerancyjne na krótsze/niepełne kody (przydatne np. przy
/// inicjowaniu pól edycji) — ścisłą walidację formatu (dokładnie 5 cyfr),
/// tam gdzie ma znaczenie, robi wywołujący (patrz start_shift_screen.dart).
String obiegPart(String obiegAndTrain) =>
    obiegAndTrain.length >= 2 ? obiegAndTrain.substring(0, 2) : obiegAndTrain;

String trainPart(String obiegAndTrain) =>
    obiegAndTrain.length > 2 ? obiegAndTrain.substring(2) : '';

String combineObiegTrain(String obieg, String train) => '$obieg$train';
