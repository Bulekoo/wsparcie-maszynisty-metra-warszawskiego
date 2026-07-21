/// Kategoria usterki dla taboru z diagnostyką pokładową (Siemens Inspiro,
/// Škoda Varsovia). Znaczenie poszczególnych liter i sposób postępowania
/// zostaną dopisane później — na razie to tylko kod przekazywany dalej do
/// instruktora/administratora.
enum FaultCategory { a, b, c, d, e, l }

extension FaultCategoryLabel on FaultCategory {
  String get code => name.toUpperCase();
}
