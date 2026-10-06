/// Nr ew. (numer służbowy) w pliku operatora ma zawsze 4 cyfry z zerami
/// wiodącymi ('0123') — tak zapisuje go ContactFileParser. Wszystkie
/// dopasowania w aplikacji (duplikaty w spisie, konto po serviceNumber,
/// płachta, cross-check OCR) to porównania dokładnych stringów, więc '123'
/// wpisane ręcznie i '0123' z pliku byłyby dwiema różnymi osobami. Tu
/// sprowadzamy obie postacie do jednej; wartość nienumeryczna (pusta, z
/// literami) wraca tylko przycięta, żeby niczego nie zgadywać.
String normalizeEvidenceNumber(String raw) {
  final trimmed = raw.trim();
  if (!RegExp(r'^\d+$').hasMatch(trimmed)) return trimmed;
  final withoutLeadingZeros = trimmed.replaceFirst(RegExp(r'^0+(?=\d)'), '');
  return withoutLeadingZeros.padLeft(4, '0');
}
