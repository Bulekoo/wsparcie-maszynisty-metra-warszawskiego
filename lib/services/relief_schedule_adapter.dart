import '../data/repositories/schedule_repository.dart';
import '../models/relief_break.dart';
import '../models/train_run.dart';

/// Buduje oś czasu obiegów ([ReliefObieg]) z danych rozkładu tej aplikacji
/// (SQLite, już zasilonego z assets/schedules.json), zamiast z osobnego
/// pliku xlsx jak w oryginalnym `metro-relief-planner`. Odtwarza dokładnie
/// tę samą logikę co `src/lib/rozklad.ts` (koła 2. zmiany, wjazd 2. zmiany,
/// całozmianowość) — patrz komentarze przy poszczególnych funkcjach.
class ReliefScheduleAdapter {
  final _repo = ScheduleRepository();

  static const int _shift2End = 22 * 3600;
  static const int _shift2DefaultStart = 14 * 3600;

  /// Zjazd po tej godzinie = zmiennik na linii / całodobowy → maszynista
  /// pracuje pełną zmianę, nie liczymy kół → zawsze cała.
  static const int _reliefOnLine = 21 * 3600;
  static const int _fullServiceFrom = 15 * 3600;

  Future<List<ReliefObieg>> buildObiegi({required int lineId, required String dayType}) async {
    final stations = await _repo.getStations(lineId);
    final seqByCode = {for (final s in stations) s.code: s.sequence};
    final obiegNumbers = await _repo.getObiegNumbers(lineId, dayType);

    final result = <ReliefObieg>[];
    for (final summary in obiegNumbers) {
      final runs = await _repo.getRunsForObieg(lineId, dayType, summary.obiegNumber);
      final obieg = _buildObieg(summary.obiegNumber, runs, seqByCode);
      if (obieg != null) result.add(obieg);
    }
    return result;
  }

  /// Czy którykolwiek przystanek obiegu ma notatkę o sprzątaniu/odstawieniu
  /// (zamiast zwykłego zjazdu na STP) — dotyczy tylko obiegów S/D.
  bool _hasCleaningNote(List<TrainRun> runs) {
    for (final run in runs) {
      for (final stop in run.stopTimes) {
        if (stop.note != null && stop.note!.toLowerCase().contains('sprz')) return true;
      }
    }
    return false;
  }

  ObiegType _classify(String id) {
    if (id.startsWith('S')) return ObiegType.s;
    if (id.startsWith('D')) return ObiegType.d;
    return ObiegType.full;
  }

  /// Spłaszcza wszystkie kursy obiegu (posortowane już wg startSeconds) w
  /// jedną, monotonicznie rosnącą oś czasu (sekundy od północy pierwszego
  /// kursu) — dodaje 86400 za każdym razem, gdy kolejny kurs "zawija się"
  /// względem poprzedniego (przejście przez północ między kursami).
  List<({String code, int t, int seq})> _flatten(List<TrainRun> runs, Map<String, int> seqByCode) {
    final out = <({String code, int t, int seq})>[];
    var dayOffset = 0;
    var lastT = -1;
    for (final run in runs) {
      for (final stop in run.stopTimes) {
        final raw = stop.scheduledSeconds;
        if (raw == null) continue;
        final seq = seqByCode[stop.stationCode];
        if (seq == null) continue;
        var t = raw + dayOffset;
        if (t < lastT - 3600) {
          // zawinięcie przez północ (duży skok wstecz) — dolicz dobę i przelicz
          dayOffset += 86400;
          t = raw + dayOffset;
        }
        out.add((code: stop.stationCode, t: t, seq: seq));
        lastT = t;
      }
    }
    return out;
  }

  ReliefObieg? _buildObieg(String id, List<TrainRun> runs, Map<String, int> seqByCode) {
    final flat = _flatten(runs, seqByCode);
    if (flat.isEmpty) return null;

    // Zdarzenia na stacjach przerwowych, z kierunkiem wywnioskowanym z
    // porównania kolejności linii (sequence) z POPRZEDNIM przystankiem na
    // pełnej osi (nie tylko poprzednim zdarzeniem przerwowym) — dokładniej
    // niż poleganie wyłącznie na kolumnach kierunku z arkusza.
    final events = <StationEvent>[];
    for (var i = 0; i < flat.length; i++) {
      final s = BreakStationCode.fromCode(flat[i].code);
      if (s == null) continue;
      ReliefDir? dir;
      if (i > 0 && flat[i].seq != flat[i - 1].seq) {
        dir = flat[i].seq > flat[i - 1].seq ? ReliefDir.mlociny : ReliefDir.kabaty;
      } else if (i + 1 < flat.length && flat[i + 1].seq != flat[i].seq) {
        dir = flat[i + 1].seq > flat[i].seq ? ReliefDir.mlociny : ReliefDir.kabaty;
      }
      if (dir == null) continue; // brak sposobu ustalenia kierunku (odosobniony punkt) — pomiń
      events.add(StationEvent(t: flat[i].t, station: s, dir: dir));
    }
    if (events.isEmpty) return null;
    events.sort((a, b) => a.t.compareTo(b.t));

    final lapSec = _lapDuration(events);
    final entry2nd = _shift2Start(events);
    final lastT = events.last.t;
    final loops = _countLoops2nd(events, lapSec, entry2nd, lastT);

    final type = _classify(id);
    final cleaning = type != ObiegType.full && _hasCleaningNote(runs);

    return ReliefObieg(
      id: id,
      type: type,
      events: events,
      firstT: events.first.t,
      lastT: lastT,
      seqOrder: 0,
      loops: loops,
      lapSec: lapSec,
      throughShift: lastT >= _reliefOnLine,
      entry2nd: entry2nd,
      cleaning: cleaning,
    );
  }

  /// Pierwsze zdarzenie po przerwie >60 min (po 12:00) — wjazd na 2. zmianę
  /// po realnym postoju; null gdy obieg jedzie ciągiem (przejęcie na linii).
  StationEvent? _afternoonEntry(List<StationEvent> ev) {
    for (var i = 1; i < ev.length; i++) {
      if (ev[i].t - ev[i - 1].t > 3600 && ev[i].t >= 12 * 3600) return ev[i];
    }
    if (ev.isNotEmpty && ev.first.t >= 12 * 3600) return ev.first;
    return null;
  }

  int _shift2Start(List<StationEvent> ev) => _afternoonEntry(ev)?.t ?? _shift2DefaultStart;

  int? _modeMin(List<int> secs) {
    if (secs.isEmpty) return null;
    final cnt = <int, int>{};
    for (final s in secs) {
      final m = (s / 60).round();
      cnt[m] = (cnt[m] ?? 0) + 1;
    }
    var best = 1 << 30;
    var bestN = -1;
    for (final entry in cnt.entries) {
      if (entry.value > bestN || (entry.value == bestN && entry.key < best)) {
        best = entry.key;
        bestN = entry.value;
      }
    }
    return best;
  }

  /// Czas jednego koła = dominująca wartość odstępu między kolejnymi
  /// odjazdami A1→Młociny w pełnym ruchu popołudniowym (od 15:00); fallback:
  /// dominanta całodobowa, a gdy brak danych — 84 min.
  int _lapDuration(List<StationEvent> ev) {
    final a1n = ev.where((e) => e.station == BreakStation.a1 && e.dir == ReliefDir.mlociny).map((e) => e.t).toList()
      ..sort();
    final all = <int>[];
    final pm = <int>[];
    for (var i = 1; i < a1n.length; i++) {
      final g = a1n[i] - a1n[i - 1];
      if (g >= 3 * 3600) continue;
      all.add(g);
      if (a1n[i] >= _fullServiceFrom) pm.add(g);
    }
    final m = _modeMin(pm) ?? _modeMin(all) ?? 84;
    return m * 60;
  }

  /// Koła 2. zmiany = przejechany odcinek linii w jednostkach pełnej pętli
  /// (każda półpętla kraniec↔kraniec = 0,5) + ułamkowe odcinki dojazdu/zjazdu
  /// poza krańcem, tylko przy starcie po realnym postoju (nie przy
  /// przejęciu obiegu w ruchu). Zmiennik na linii/całodobowy → +∞.
  double _countLoops2nd(List<StationEvent> ev, int lapSec, int entry2nd, int lastT) {
    if (lastT >= _reliefOnLine) return double.infinity;
    final reliefOnLine = _afternoonEntry(ev) == null;
    final zjazd = lastT < _shift2End ? lastT : _shift2End;
    final seg = ev.where((e) => e.t >= entry2nd - 60 && e.t <= zjazd).toList();
    if (seg.length < 2) return 0;
    bool isTerm(BreakStation s) => s == BreakStation.a1 || s == BreakStation.a23;
    final visits = <int>[];
    BreakStation? prevTerm;
    for (final e in seg) {
      if (!isTerm(e.station)) continue;
      if (e.station != prevTerm) {
        visits.add(e.t);
        prevTerm = e.station;
      }
    }
    if (visits.length < 2) return (zjazd - entry2nd) / lapSec;
    final full = 0.5 * (visits.length - 1);
    final lead = reliefOnLine ? 0.0 : (visits.first - seg.first.t) / lapSec;
    final tail = reliefOnLine ? 0.0 : (seg.last.t - visits.last) / lapSec;
    return full + lead + tail;
  }
}
