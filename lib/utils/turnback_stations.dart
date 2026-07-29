/// Stacje z możliwością nawrotu składu — używane przez
/// line_closure_truncation.dart do wyznaczenia, gdzie kończy się skrócona
/// pętla po zamknięciu odcinka (patrz LineClosure). Lista M2 jest celowo
/// pusta (nie podana) — zamknięcie na M2 dostanie baner/podświetlenie, ale
/// bez automatycznego skracania kursu, dopóki ktoś nie uzupełni tej listy.
const Map<String, List<String>> turnbackStationCodesByLine = {
  'M1': ['A1', 'A4', 'A7', 'A11', 'A13', 'A17', 'A18', 'A20', 'A23'],
  'M2': [],
};

List<String> turnbackStationsForLine(String line) =>
    turnbackStationCodesByLine[line] ?? const [];
