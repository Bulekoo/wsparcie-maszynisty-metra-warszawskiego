/// Model danych dla planowania przerw na podmiany maszynistów — port
/// (zachowujący zasady z ZASADY.md) narzędzia `metro-relief-planner`.
/// Patrz [ReliefEngine] dla samego algorytmu doboru przerw.
library;

/// Kierunek jazdy pociągu. Młociny = w stronę A23, Kabaty = w stronę A1.
enum ReliefDir { kabaty, mlociny }

extension ReliefDirLabel on ReliefDir {
  String get label => this == ReliefDir.kabaty ? 'Kabaty' : 'Młociny';

  ReliefDir get opposite => this == ReliefDir.kabaty ? ReliefDir.mlociny : ReliefDir.kabaty;
}

/// Rodzaj przerwy wg ZASADY.md §3.
enum BreakKind { cala, godzinka, polowka, szczeniak }

extension BreakKindLabel on BreakKind {
  String get label {
    switch (this) {
      case BreakKind.cala:
        return 'cała';
      case BreakKind.godzinka:
        return 'godzinka';
      case BreakKind.polowka:
        return 'połówka';
      case BreakKind.szczeniak:
        return 'szczeniak';
    }
  }

  /// Równowartość w "całych" do liczenia limitu obciążenia rezerwowego (R13).
  double get calaEq {
    switch (this) {
      case BreakKind.cala:
        return 1;
      case BreakKind.godzinka:
        return 2 / 3;
      case BreakKind.polowka:
        return 0.5;
      case BreakKind.szczeniak:
        return 1 / 3;
    }
  }
}

/// Kolejność skracania przerwy, gdy brakuje rezerwowych (od najdłuższej).
const List<BreakKind> kBreakDowngradeOrder = [
  BreakKind.cala,
  BreakKind.godzinka,
  BreakKind.polowka,
  BreakKind.szczeniak,
];

/// Typ obiegu wg oznaczenia w rozkładzie.
enum ObiegType { full, s, d }

/// Typy taboru do autoryzacji maszynisty rezerwowego.
enum TrainType { t81, inspiro, skoda, metropolis }

extension TrainTypeLabel on TrainType {
  String get label {
    switch (this) {
      case TrainType.t81:
        return '81';
      case TrainType.inspiro:
        return 'Inspiro';
      case TrainType.skoda:
        return 'Škoda';
      case TrainType.metropolis:
        return 'Metropolis';
    }
  }
}

/// Stacje przerwowe (mają rezerwowych) — ZASADY.md §2/§3.
enum BreakStation { a1, a7, a11, a18, a23 }

extension BreakStationCode on BreakStation {
  String get code {
    switch (this) {
      case BreakStation.a1:
        return 'A1';
      case BreakStation.a7:
        return 'A7';
      case BreakStation.a11:
        return 'A11';
      case BreakStation.a18:
        return 'A18';
      case BreakStation.a23:
        return 'A23';
    }
  }

  static BreakStation? fromCode(String code) {
    for (final s in BreakStation.values) {
      if (s.code == code) return s;
    }
    return null;
  }
}

/// Pojedyncze minięcie stacji przerwowej przez pociąg (sekundy od północy).
class StationEvent {
  final int t;
  final BreakStation station;
  final ReliefDir dir;

  const StationEvent({required this.t, required this.station, required this.dir});
}

/// Znormalizowany obieg — pełna oś czasu minięć stacji przerwowych w ciągu doby.
class ReliefObieg {
  final String id;
  final ObiegType type;
  final List<StationEvent> events;
  final int firstT;
  final int lastT;
  final int seqOrder;

  /// Liczba kół W OBRĘBIE OKNA WYBRANEJ ZMIANY (wjazd → zjazd/koniec okna) —
  /// mało kół = szczyt, kandydat na połówkę. `double.infinity` dla obiegów
  /// przechodzących ciągiem przez całe okno (pracują całą zmianę → zawsze
  /// cała).
  final double loops;

  /// Czas jednego koła (mediana, w sekundach) — podstawa liczenia [loops].
  final int lapSec;

  /// Obieg jedzie ciągiem przez całe okno wybranej zmiany (brak postoju
  /// w środku) — kół nie liczymy, z definicji dostaje całą.
  final bool throughShift;

  /// Realny start maszynisty NA WYBRANEJ ZMIANIE (sekundy od północy) —
  /// podstawa R3 (max 6h ciągłej pracy: 1. przerwa najpóźniej start+6h).
  final int shiftEntryT;

  /// Pociąg idzie na sprzątanie/odstawienie po zjeździe (nie zwykły zjazd na
  /// STP) — wykryte z notatek rozkładu; dotyczy tylko obiegów S/D.
  final bool cleaning;

  const ReliefObieg({
    required this.id,
    required this.type,
    required this.events,
    required this.firstT,
    required this.lastT,
    required this.seqOrder,
    required this.loops,
    required this.lapSec,
    required this.throughShift,
    required this.shiftEntryT,
    this.cleaning = false,
  });
}

/// Maszynista rezerwowy (imienny) z macierzystą stacją.
class Reserve {
  final String id;
  final String name;
  final BreakStation station;

  /// Wykluczony z podmian (nie przydzielać automatycznie).
  final bool blocked;

  /// Rezerwa ruchowa A1 (R17): ten JEDEN rezerwowy z Kabat zostaje pod ręką
  /// → domyślny limit 1 koło. Bez tej flagi brak ograniczenia liczby podmian.
  final bool rolling;

  /// Maksymalna liczba podmian (oprócz limitu ~4,5h/3 koła równoważne).
  final int? maxJobs;

  /// Wymuszone obiegi do podmiany przez tego rezerwowego (id obiegów).
  final List<String> pins;

  /// Tylko ręcznie: robi WYŁĄCZNIE wpisane piny, silnik nie dokłada nic.
  final bool manualOnly;

  /// Dostępność: od której/do której godziny pracuje (sekundy od północy) — R18.
  final int? availFrom;
  final int? availTo;

  /// Autoryzacje na typy taboru — rezerwowy podmienia tylko pociąg, na który
  /// ma autoryzację (informacyjnie w tej wersji — silnik jeszcze nie
  /// dopasowuje wg typu taboru obiegu, bo rozkład go nie niesie).
  final List<TrainType> auth;

  /// Dowolny opis autoryzacji — pojawia się przy rezerwowym w panelu.
  final String? authNote;

  const Reserve({
    required this.id,
    required this.name,
    required this.station,
    this.blocked = false,
    this.rolling = false,
    this.maxJobs,
    this.pins = const [],
    this.manualOnly = false,
    this.availFrom,
    this.availTo,
    this.auth = const [],
    this.authNote,
  });

  Reserve copyWith({
    String? name,
    BreakStation? station,
    bool? blocked,
    bool? rolling,
    int? Function()? maxJobs,
    List<String>? pins,
    bool? manualOnly,
    int? Function()? availFrom,
    int? Function()? availTo,
    List<TrainType>? auth,
    String? Function()? authNote,
  }) =>
      Reserve(
        id: id,
        name: name ?? this.name,
        station: station ?? this.station,
        blocked: blocked ?? this.blocked,
        rolling: rolling ?? this.rolling,
        maxJobs: maxJobs != null ? maxJobs() : this.maxJobs,
        pins: pins ?? this.pins,
        manualOnly: manualOnly ?? this.manualOnly,
        availFrom: availFrom != null ? availFrom() : this.availFrom,
        availTo: availTo != null ? availTo() : this.availTo,
        auth: auth ?? this.auth,
        authNote: authNote != null ? authNote() : this.authNote,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'station': station.code,
        'blocked': blocked,
        'rolling': rolling,
        'maxJobs': maxJobs,
        'pins': pins,
        'manualOnly': manualOnly,
        'availFrom': availFrom,
        'availTo': availTo,
        'auth': auth.map((a) => a.name).toList(),
        'authNote': authNote,
      };

  factory Reserve.fromMap(Map<String, dynamic> map) => Reserve(
        id: map['id'] as String,
        name: map['name'] as String? ?? '',
        station: BreakStationCode.fromCode(map['station'] as String? ?? '') ?? BreakStation.a1,
        blocked: map['blocked'] as bool? ?? false,
        rolling: map['rolling'] as bool? ?? false,
        maxJobs: map['maxJobs'] as int?,
        pins: (map['pins'] as List?)?.cast<String>() ?? const [],
        manualOnly: map['manualOnly'] as bool? ?? false,
        availFrom: map['availFrom'] as int?,
        availTo: map['availTo'] as int?,
        auth: (map['auth'] as List?)
                ?.map((n) => TrainType.values.where((t) => t.name == n).firstOrNull)
                .whereType<TrainType>()
                .toList() ??
            const [],
        authNote: map['authNote'] as String?,
      );
}

extension _FirstOrNullTT<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

/// Maksymalny łączny (równoważny) czas podmian jednego rezerwowego — R13,
/// odpowiednik ~4,5h / 3 całe.
const double kMaxReserveLoadEq = 3;
const double _loadEps = 1e-6;

bool reserveFull(double loadEq) => loadEq >= kMaxReserveLoadEq - _loadEps;

bool fitsLoad(double loadEq, BreakKind kind) => loadEq + kind.calaEq <= kMaxReserveLoadEq + _loadEps;

/// Zaplanowana podmiana na przerwę.
class BreakAssignment {
  final String obiegId;
  final BreakStation station;
  final ReliefDir dir;
  final int startT;
  final BreakKind kind;
  final int durationMin;

  /// Przydzielony rezerwowy (null = nieobsadzony / "BRAK").
  final String? reserveId;

  /// Czy ustawione ręcznie przez dyspozytora.
  final bool manual;

  /// R20: podmiana wymaga przejścia na przeciwny peron w ciasnym oknie.
  final bool crossTrack;

  const BreakAssignment({
    required this.obiegId,
    required this.station,
    required this.dir,
    required this.startT,
    required this.kind,
    required this.durationMin,
    this.reserveId,
    this.manual = false,
    this.crossTrack = false,
  });

  BreakAssignment copyWith({
    BreakStation? station,
    ReliefDir? dir,
    int? startT,
    BreakKind? kind,
    int? durationMin,
    String? Function()? reserveId,
    bool? manual,
    bool? crossTrack,
  }) =>
      BreakAssignment(
        obiegId: obiegId,
        station: station ?? this.station,
        dir: dir ?? this.dir,
        startT: startT ?? this.startT,
        kind: kind ?? this.kind,
        durationMin: durationMin ?? this.durationMin,
        reserveId: reserveId != null ? reserveId() : this.reserveId,
        manual: manual ?? this.manual,
        crossTrack: crossTrack ?? this.crossTrack,
      );

  int get endT => startT + durationMin * 60;

  Map<String, dynamic> toMap() => {
        'obiegId': obiegId,
        'station': station.code,
        'dir': dir.name,
        'startT': startT,
        'kind': kind.name,
        'durationMin': durationMin,
        'reserveId': reserveId,
        'manual': manual,
        'crossTrack': crossTrack,
      };

  static BreakAssignment? fromMap(Map<String, dynamic> map) {
    final station = BreakStationCode.fromCode(map['station'] as String? ?? '');
    if (station == null) return null;
    final dirName = map['dir'] as String?;
    final dir = ReliefDir.values.where((d) => d.name == dirName).firstOrNull;
    if (dir == null) return null;
    final kindName = map['kind'] as String?;
    final kind = BreakKind.values.where((k) => k.name == kindName).firstOrNull;
    if (kind == null) return null;
    return BreakAssignment(
      obiegId: map['obiegId'] as String? ?? '',
      station: station,
      dir: dir,
      startT: map['startT'] as int? ?? 0,
      kind: kind,
      durationMin: map['durationMin'] as int? ?? 0,
      reserveId: map['reserveId'] as String?,
      manual: map['manual'] as bool? ?? false,
      crossTrack: map['crossTrack'] as bool? ?? false,
    );
  }
}

/// Maksymalna liczba przerw na jeden obieg (R16).
const int kMaxBreaksPerObieg = 2;

/// R20: zakładany bufor na przejście między peronami (minuty).
const int kXferBufferMin = 5;

/// Czy pociąg wraca na stację PRZECIWNYM torem — "cała" wraca tym samym
/// torem (pełna pętla); połówka/godzinka/szczeniak zawracają na krańcu.
bool returnsOppositeTrack(BreakKind kind) => kind != BreakKind.cala;

/// Wynik planowania.
class ReliefPlan {
  /// klucz = id obiegu → lista przerw (R16: obieg może mieć kilka).
  final Map<String, List<BreakAssignment>> assignments;

  /// Obiegi bez obsadzonego rezerwowego (mają co najwyżej BRAK-slot).
  final List<String> unassigned;

  const ReliefPlan({required this.assignments, required this.unassigned});

  static const empty = ReliefPlan(assignments: {}, unassigned: []);

  // Ręczne poprawki ekranu NIGDY nie mutują `assignments`/`unassigned` w
  // miejscu: [empty] i plan z `planBreaks` przy samych zablokowanych
  // rezerwowych niosą `const {}`, więc `.add`/`.remove` rzucało
  // UnsupportedError (w release — cicho nic nie zapisywało). Każda poprawka
  // buduje nowy plan z kopią kolekcji.

  /// Obieg jest obsadzony tylko wtedy, gdy ma wpis z rezerwowym — sam
  /// placeholder "BRAK" (reserveId == null) zostawiony przez silnik
  /// (fallbackBrak) obsadą nie jest.
  static bool _hasReserve(List<BreakAssignment> list) => list.any((a) => a.reserveId != null);

  /// Nowy plan, w którym obieg [obiegId] ma dokładnie [list] przerw (pusta
  /// lista = obieg bez przerw). Przynależność do `unassigned` wynika z tego,
  /// czy w [list] jest ktoś obsadzony — żeby nagłówek "N BRAK" i pula
  /// obiegów do obsadzenia przez wolnego szczytowca nie rozjeżdżały się
  /// z kafelkami.
  ReliefPlan withObiegAssignments(String obiegId, List<BreakAssignment> list) {
    final newAssignments = {
      for (final e in assignments.entries)
        if (e.key != obiegId) e.key: List<BreakAssignment>.of(e.value),
    };
    if (list.isNotEmpty) newAssignments[obiegId] = List<BreakAssignment>.of(list);
    final newUnassigned = unassigned.where((id) => id != obiegId).toList();
    if (!_hasReserve(list)) newUnassigned.add(obiegId);
    return ReliefPlan(assignments: newAssignments, unassigned: newUnassigned);
  }

  /// Podmienia TYLKO wpis nr [index] obiegu na [assignment] (R16: obieg może
  /// mieć kilka przerw) — pozostałe zostają. [index] poza listą = dopisanie
  /// nowej przerwy. Ręczna edycja z kafelka wcześniej nadpisywała CAŁĄ listę
  /// jedną przerwą i druga przerwa obiegu znikała bez ostrzeżenia.
  ReliefPlan withObiegAssignmentReplaced(String obiegId, int index, BreakAssignment assignment) {
    final list = List<BreakAssignment>.of(assignments[obiegId] ?? const []);
    if (index >= 0 && index < list.length) {
      list[index] = assignment;
    } else {
      list.add(assignment);
    }
    return withObiegAssignments(obiegId, list);
  }

  /// Usuwa TYLKO wpis nr [index] obiegu; indeks poza listą nic nie zmienia.
  ReliefPlan withObiegAssignmentRemoved(String obiegId, int index) {
    final list = List<BreakAssignment>.of(assignments[obiegId] ?? const []);
    if (index < 0 || index >= list.length) return this;
    list.removeAt(index);
    return withObiegAssignments(obiegId, list);
  }

  /// Dokłada [assignment] obiegowi, ZASTĘPUJĄC jego placeholdery "BRAK" —
  /// inaczej kafelek po obsadzeniu szczytowcem dalej świecił na czerwono
  /// „BRAK +1", bo placeholder zostawał pierwszy na liście.
  ReliefPlan withAssignment(BreakAssignment assignment) {
    final kept = (assignments[assignment.obiegId] ?? const []).where((a) => a.reserveId != null);
    return withObiegAssignments(assignment.obiegId, [...kept, assignment]);
  }

  /// Cofa WYŁĄCZNIE przerwy należące do [reserveId]; obieg, któremu zostały
  /// same placeholdery albo nic, wraca do `unassigned`.
  ReliefPlan withoutReserve(String reserveId) {
    var plan = this;
    for (final e in assignments.entries) {
      if (!e.value.any((a) => a.reserveId == reserveId)) continue;
      plan = plan.withObiegAssignments(e.key, e.value.where((a) => a.reserveId != reserveId).toList());
    }
    return plan;
  }
}

String hhmm(int sec) {
  final h = sec ~/ 3600;
  final m = (sec % 3600) ~/ 60;
  return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
}
