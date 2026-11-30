import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/shift_repository.dart';
import '../models/capability.dart';
import '../models/special_order.dart';
import '../models/special_order_template.dart';
import '../providers/auth_provider.dart';
import '../services/auth_service.dart';
import '../services/special_order_sync_service.dart';
import '../widgets/special_order_document.dart';
import '../widgets/special_order_form/day_orders_watch.dart';
import '../widgets/special_order_form/special_order_draft.dart';
import 'special_order_issue_screen.dart';

/// Po jakim czasie bez potwierdzenia rozkaz jest na tablicy wyróżniany.
/// Rozkaz jest dyktowany przez radio i maszynista potwierdza go od ręki —
/// trzy minuty ciszy znaczą, że coś nie doszło i trzeba wrócić do radia.
const kSpecialOrderAckOverdue = Duration(minutes: 3);

/// Jak długo po północy potwierdzony rozkaz z poprzedniej doby zostaje na
/// tablicy „dziś". Rozkaz typu „ruch dwukierunkowy do odwołania" obowiązuje
/// przez noc, a po zmianie daty wydający nie może go zgubić z oczu.
const kSpecialOrderCarryOver = Duration(hours: 12);

/// Ile rozkaz czeka na potwierdzenie; `null`, gdy już nie czeka.
Duration? specialOrderWaiting(SpecialOrder order, DateTime now) {
  if (!order.awaitsAcknowledgement) return null;
  final waited = now.difference(order.issuedAt);
  return waited.isNegative ? Duration.zero : waited;
}

bool isSpecialOrderOverdue(SpecialOrder order, DateTime now) {
  final waited = specialOrderWaiting(order, now);
  return waited != null && waited > kSpecialOrderAckOverdue;
}

/// „4 min", „1 godz. 12 min" — czas oczekiwania na potwierdzenie.
String formatOrderWaiting(Duration waited) {
  final minutes = waited.inMinutes;
  if (minutes < 1) return 'niecałą minutę';
  if (minutes < 60) return '$minutes min';
  return '${minutes ~/ 60} godz. ${minutes % 60} min';
}

/// Kolejność na tablicy: najpierw rozkazy czekające na potwierdzenie (te
/// wymagają uwagi wydającego), a wśród nich najdłużej czekający na samej
/// górze; pod nimi reszta, najnowsze pierwsze.
List<SpecialOrder> sortSpecialOrdersForBoard(Iterable<SpecialOrder> orders) {
  final waiting = [
    for (final o in orders)
      if (o.awaitsAcknowledgement) o,
  ]..sort((a, b) => a.issuedAt.compareTo(b.issuedAt));
  final rest = [
    for (final o in orders)
      if (!o.awaitsAcknowledgement) o,
  ]..sort((a, b) => b.issuedAt.compareTo(a.issuedAt));
  return [...waiting, ...rest];
}

/// Rozkazy z poprzedniej doby, które tablica „dziś" nadal pokazuje: czekające
/// na potwierdzenie oraz potwierdzone i nieodwołane mniej niż
/// [kSpecialOrderCarryOver] temu. Bez tego o północy z tablicy znikałyby
/// rozkazy, które właśnie obowiązują albo na które nikt jeszcze nie
/// odpowiedział.
List<SpecialOrder> specialOrdersCarriedOver(Iterable<SpecialOrder> previousDay, DateTime now) => [
      for (final o in previousDay)
        if (o.awaitsAcknowledgement ||
            (o.status == SpecialOrderStatus.acknowledged &&
                now.difference(o.acknowledgedAt ?? o.issuedAt) < kSpecialOrderCarryOver))
          o,
    ];

/// Jednoznaczne wskazanie rozkazu: numeracja jest osobna dla M1, M2 i STP,
/// więc sam „S nr 7" nie mówi, o który rozkaz chodzi — „S nr 7 (M2, poc. 5/23)".
String specialOrderLabel(SpecialOrder order) =>
    '${order.kind.code} nr ${order.number} (${order.place.code}, poc. ${order.trainLabel})';

/// Krótka informacja dla wydającego, że maszynista potwierdził rozkaz.
String specialOrderAcknowledgedMessage(SpecialOrder order) {
  final at = order.acknowledgedAt;
  final who = order.acknowledgedByName.isEmpty ? order.recipientName : order.acknowledgedByName;
  return 'Rozkaz ${specialOrderLabel(order)} potwierdzony przez $who'
      '${at == null ? '' : ' o ${formatOrderTime(at)}'}';
}

/// Komunikat po nieudanym ODCZYCIE rozkazów (tablica, szczegóły).
String describeSpecialOrderLoadError(Object error) {
  if (error is FirebaseException && error.code == 'permission-denied') {
    return 'Brak uprawnień do podglądu rozkazów.';
  }
  return 'Nie udało się wczytać rozkazów (brak sieci?). Stan rozkazów jest nieznany.';
}

/// „Wydał" / „Odwołał" — nazwisko zalogowanego tak, jak w reszcie aplikacji.
String specialOrderIssuerName(AppUser user) => user.displayName;

/// Kto wydaje: konto podane parametrem (testy, podgląd) albo zalogowane.
AppUser? resolveSpecialOrderIssuer(BuildContext context, AppUser? injected) =>
    injected ?? context.watch<AuthProvider>().appUser;

/// Ekran dla konta bez [Capability.issueSpecialOrders] — kafelek i tak jest
/// bramkowany w nawigacji, ale ekran nie polega na tym, kto go otworzył.
class SpecialOrdersNoAccess extends StatelessWidget {
  const SpecialOrdersNoAccess({super.key});

  @override
  Widget build(BuildContext context) => const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lock_outline, size: 48),
              SizedBox(height: 12),
              Text(
                'To konto nie ma uprawnienia do wydawania rozkazów szczególnych.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 16),
              ),
            ],
          ),
        ),
      );
}

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// Dzień wcześniej/później przez składniki daty, a nie odjęcie 24 h: w dniu
/// zmiany czasu doba ma 23 albo 25 godzin i odejmowanie godzin trafiało w
/// ten sam dzień albo przeskakiwało o dwa.
DateTime _addDays(DateTime d, int days) => DateTime(d.year, d.month, d.day + days);

/// Filtr tablicy. Numeracja jest osobna dla każdego miejsca, a na wspólnym
/// stanowisku kilku wydających widzi nawzajem swoje rozkazy.
enum SpecialOrdersBoardFilter { all, mine, m1, m2, stp }

extension on SpecialOrdersBoardFilter {
  String get label => switch (this) {
        SpecialOrdersBoardFilter.all => 'Wszystkie',
        SpecialOrdersBoardFilter.mine => 'Moje',
        SpecialOrdersBoardFilter.m1 => 'M1',
        SpecialOrdersBoardFilter.m2 => 'M2',
        SpecialOrdersBoardFilter.stp => 'STP',
      };

  SpecialOrderPlace? get place => switch (this) {
        SpecialOrdersBoardFilter.m1 => SpecialOrderPlace.m1,
        SpecialOrdersBoardFilter.m2 => SpecialOrderPlace.m2,
        SpecialOrdersBoardFilter.stp => SpecialOrderPlace.stp,
        _ => null,
      };

  bool matches(SpecialOrder order, String issuerUid) => switch (this) {
        SpecialOrdersBoardFilter.all => true,
        SpecialOrdersBoardFilter.mine => order.issuedByUid == issuerUid,
        _ => order.place == place,
      };
}

/// Tablica wydającego: rozkazy „S" i „O" z wybranego dnia, na żywo.
///
/// Wydający musi z niej wyczytać jedno: które rozkazy maszynista już
/// potwierdził, a które nadal wiszą. Dlatego nieprzyjęte są na górze, długo
/// nieprzyjęte są wyróżnione, a potwierdzenie przychodzące przy otwartej
/// tablicy jest ogłaszane osobnym komunikatem.
class SpecialOrdersBoardScreen extends StatefulWidget {
  final SpecialOrderSyncService? service;
  final ShiftRepository? shiftRepository;

  /// Zalogowany wydający; domyślnie konto z [AuthProvider].
  final AppUser? issuer;
  final DateTime Function()? now;

  /// Dzień pokazywany po otwarciu; domyślnie dziś.
  final DateTime? initialDate;

  /// Źródło płachty drużyn przekazywane do formularza wydawania.
  final CrewRosterWatch? rosterWatch;

  const SpecialOrdersBoardScreen({
    super.key,
    this.service,
    this.shiftRepository,
    this.issuer,
    this.now,
    this.initialDate,
    this.rosterWatch,
  });

  @override
  State<SpecialOrdersBoardScreen> createState() => _SpecialOrdersBoardScreenState();
}

class _SpecialOrdersBoardScreenState extends State<SpecialOrdersBoardScreen> {
  late final SpecialOrderSyncService _service = widget.service ?? SpecialOrderSyncService();
  late DateTime _date = _dateOnly(widget.initialDate ?? _now());

  /// „Dziś" przy ostatnim spojrzeniu na zegar — po nim poznajemy północ.
  late DateTime _today = _dateOnly(_now());

  late final DayOrdersWatch _day = DayOrdersWatch(_service, _onOrders);

  /// Poprzednia doba — słuchana tylko, gdy tablica pokazuje „dziś".
  late final DayOrdersWatch _previous = DayOrdersWatch(_service, _onOrders);

  SpecialOrdersBoardFilter _filter = SpecialOrdersBoardFilter.all;

  /// Tablica sama przeszła przez północ na nową dobę — mówimy to wprost.
  String? _rolloverNotice;

  /// Stany z poprzedniego odczytu — po nich poznajemy, że rozkaz właśnie
  /// przeszedł z „czeka" na „potwierdzony".
  Map<String, SpecialOrderStatus> _lastStatuses = {};

  /// Odświeża czasy oczekiwania („czeka 4 min") bez nowych danych z bazy i
  /// pilnuje północy.
  Timer? _ticker;

  DateTime _now() => (widget.now ?? DateTime.now)();

  bool get _isToday => _date == _today;

  @override
  void initState() {
    super.initState();
    _subscribe();
    _ticker = Timer.periodic(const Duration(seconds: 20), (_) => _tick());
  }

  @override
  void dispose() {
    _day.dispose();
    _previous.dispose();
    _ticker?.cancel();
    super.dispose();
  }

  void _subscribe() {
    _day.watch(SpecialOrder.dateKey(_date));
    if (_isToday) {
      _previous.watch(SpecialOrder.dateKey(_addDays(_date, -1)));
    } else {
      _previous.stop();
    }
  }

  void _tick() {
    if (!mounted) return;
    setState(() {
      final today = _dateOnly(_now());
      if (today == _today) return;
      final wasToday = _isToday;
      _today = today;
      if (!wasToday) return;
      // Północ przy otwartej tablicy „dziś": przechodzimy na nową dobę, a
      // rozkazy, które z poprzedniej nadal wymagają uwagi, zostają niżej.
      // Statusów nie zerujemy — potwierdzenie, które przyjdzie po północy
      // dla wczorajszego rozkazu, też ma zostać ogłoszone.
      _date = today;
      _rolloverNotice = 'Minęła północ — tablica pokazuje teraz rozkazy z dnia ${formatOrderDate(today)}. '
          'Rozkazy z poprzedniej doby, które nadal czekają albo obowiązują, są w sekcji „Z poprzedniej doby".';
      _subscribe();
    });
  }

  void _onOrders() {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final all = [...?_day.orders, if (_isToday) ...?_previous.orders];
    for (final order in all) {
      if (_lastStatuses[order.id] == SpecialOrderStatus.issued && order.status == SpecialOrderStatus.acknowledged) {
        messenger?.showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 6),
            content: Row(
              children: [
                const Icon(Icons.check_circle, color: Colors.green),
                const SizedBox(width: 12),
                Expanded(child: Text(specialOrderAcknowledgedMessage(order), style: const TextStyle(fontSize: 16))),
              ],
            ),
          ),
        );
      }
    }
    _lastStatuses = {..._lastStatuses, for (final o in all) o.id: o.status};
    setState(() {});
  }

  void _showDate(DateTime date) {
    final day = _dateOnly(date);
    if (day == _date) return;
    setState(() {
      _date = day;
      _rolloverNotice = null;
      // Inny dzień = nowa lista; jej pierwszy odczyt niczego nie
      // „potwierdza", więc nie ma czego ogłaszać.
      _lastStatuses = {};
      _subscribe();
    });
  }

  /// Najstarszy dzień do przejrzenia — rok wstecz. Starsze rozkazy nie są
  /// potrzebne przy pulpicie, a nieograniczony wybór kończył się na pustych
  /// latach.
  DateTime get _firstDate => DateTime(_today.year - 1, _today.month, _today.day);

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date.isAfter(_today) ? _today : (_date.isBefore(_firstDate) ? _firstDate : _date),
      firstDate: _firstDate,
      lastDate: _today,
      helpText: 'Rozkazy z dnia',
    );
    if (picked != null && mounted) _showDate(picked);
  }

  void _retry() => setState(() {
        _day.retry();
        if (_isToday) _previous.retry();
      });

  void _openIssue(AppUser issuer) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SpecialOrderIssueScreen(
          service: _service,
          shiftRepository: widget.shiftRepository,
          issuer: issuer,
          now: widget.now,
          rosterWatch: widget.rosterWatch,
          // Tablica zawężona do jednego miejsca: wydający pracuje właśnie
          // na nim. Bez filtra miejsca formularz każe wybrać je samemu.
          initialPlace: _filter.place,
        ),
      ),
    );
  }

  void _openDetail(SpecialOrder order, AppUser issuer) {
    Navigator.of(context).push(
      specialOrderDetailRoute(
        order: order,
        service: _service,
        shiftRepository: widget.shiftRepository,
        issuer: issuer,
        now: widget.now,
        rosterWatch: widget.rosterWatch,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final issuer = resolveSpecialOrderIssuer(context, widget.issuer);
    final allowed = issuer != null && issuer.can(Capability.issueSpecialOrders);
    return Scaffold(
      appBar: AppBar(title: const Text('Rozkazy szczególne — wydane')),
      floatingActionButton: allowed
          ? FloatingActionButton.extended(
              key: const ValueKey('issue-order'),
              onPressed: () => _openIssue(issuer),
              icon: const Icon(Icons.add),
              label: const Text('Wydaj rozkaz', style: TextStyle(fontSize: 16)),
            )
          : null,
      body: !allowed
          ? const SpecialOrdersNoAccess()
          : Column(
              children: [
                _dateBar(),
                _filterBar(),
                const Divider(height: 1),
                Expanded(child: _content(issuer)),
              ],
            ),
    );
  }

  Widget _dateBar() {
    final isToday = _isToday;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Poprzedni dzień',
            icon: const Icon(Icons.chevron_left),
            onPressed: _date.isAfter(_firstDate) ? () => _showDate(_addDays(_date, -1)) : null,
          ),
          Expanded(
            child: TextButton.icon(
              key: const ValueKey('board-date'),
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: _pickDate,
              icon: const Icon(Icons.calendar_today),
              label: Text(
                isToday ? '${formatOrderDate(_date)} (dziś)' : formatOrderDate(_date),
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          if (!isToday)
            TextButton(
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: () => _showDate(_today),
              child: const Text('Dziś', style: TextStyle(fontSize: 16)),
            ),
          IconButton(
            tooltip: 'Następny dzień',
            icon: const Icon(Icons.chevron_right),
            // Rozkazów z jutra nie ma — data rozkazu to zawsze dzień wydania.
            onPressed: isToday || _date.isAfter(_today) ? null : () => _showDate(_addDays(_date, 1)),
          ),
        ],
      ),
    );
  }

  Widget _filterBar() => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final f in SpecialOrdersBoardFilter.values)
              ChoiceChip(
                key: ValueKey('board-filter-${f.name}'),
                label: Text(f.label, style: const TextStyle(fontSize: 16)),
                selected: _filter == f,
                // Ptaszek przy wybranym filtrze — nie sam kolor.
                showCheckmark: true,
                materialTapTargetSize: MaterialTapTargetSize.padded,
                onSelected: (_) => setState(() => _filter = f),
              ),
          ],
        ),
      );

  Widget _content(AppUser issuer) {
    final error = _day.error;
    if (error != null) {
      return _CenteredState(
        icon: Icons.cloud_off,
        text: describeSpecialOrderLoadError(error),
        actionLabel: 'Ponów',
        onAction: _retry,
        isError: true,
      );
    }
    final dayOrders = _day.orders;
    if (dayOrders == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(
                _day.slow
                    ? 'Serwer nie odpowiada (brak sieci?). Rozkazy jeszcze się nie wczytały.'
                    : 'Wczytuję rozkazy…',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 16),
              ),
              if (_day.slow) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                  onPressed: _retry,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Ponów', style: TextStyle(fontSize: 16)),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final now = _now();
    bool keep(SpecialOrder o) => _filter.matches(o, issuer.uid);
    final orders = [
      for (final o in dayOrders)
        if (keep(o)) o,
    ];
    final previousDay = _addDays(_date, -1);
    final carried = _isToday
        ? [
            for (final o in specialOrdersCarriedOver(_previous.orders ?? const [], now))
              if (keep(o)) o,
          ]
        : const <SpecialOrder>[];
    final offline = _day.fromCache || (_isToday && _previous.fromCache);
    final waiting = orders.where((o) => o.awaitsAcknowledgement).length;
    // Czekające z poprzedniej doby liczą się w podsumowaniu: „wszystkie
    // przyjęte" przy niepotwierdzonym rozkazie sprzed północy byłoby
    // nieprawdą, którą wydający przeczyta zamiast listy.
    final carriedWaiting = carried.where((o) => o.awaitsAcknowledgement).length;
    final carriedNote = carriedWaiting == 0 ? '' : ' + czeka z poprzedniej doby: $carriedWaiting (niżej)';
    final filtered = _filter != SpecialOrdersBoardFilter.all;

    final items = <Widget>[
      if (offline)
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: _Banner(key: ValueKey('board-offline'), icon: Icons.cloud_off, color: Colors.orange, text: kSpecialOrdersOfflineNotice),
        ),
      if (_rolloverNotice != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _Banner(
            key: const ValueKey('board-rollover'),
            icon: Icons.nightlight_round,
            color: Colors.blue,
            text: _rolloverNotice!,
            actionLabel: 'Rozumiem',
            actionIcon: Icons.check,
            onAction: () => setState(() => _rolloverNotice = null),
          ),
        ),
      if (orders.isEmpty)
        _emptyDay(dayOrders.length, carriedWaiting: carriedWaiting)
      else ...[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Text(
            '${waiting == 0 ? 'Wszystkie rozkazy przyjęte lub odwołane (${orders.length})' : 'Czeka na potwierdzenie: $waiting z ${orders.length}'}'
            '$carriedNote'
            '${filtered ? ' — filtr „${_filter.label}"' : ''}',
            key: const ValueKey('board-summary'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
        ),
        for (final order in sortSpecialOrdersForBoard(orders)) _row(order, now, issuer),
      ],
      if (_isToday) ..._previousSection(previousDay, carried, now, issuer),
    ];

    return ListView(
      // Dolny margines: ostatni wiersz nie może chować się pod przyciskiem
      // „Wydaj rozkaz".
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
      children: items,
    );
  }

  Widget _row(SpecialOrder order, DateTime now, AppUser issuer) => SpecialOrderBoardRow(
        key: ValueKey('order-row-${order.id}'),
        order: order,
        now: now,
        onTap: () => _openDetail(order, issuer),
      );

  /// Pusty dzień. Lista z pamięci urządzenia nie mówi „brak rozkazów" —
  /// mogły zostać wydane, gdy urządzenie nie widziało serwera. Gdy rozkazy
  /// są, ale odrzuca je filtr — mówi o filtrze (także przy pamięci
  /// urządzenia: „w pamięci nie ma rozkazów" byłoby wtedy nieprawdą).
  /// [carriedWaiting] — czekające z poprzedniej doby, pokazane niżej.
  Widget _emptyDay(int unfilteredCount, {int carriedWaiting = 0}) {
    final String text;
    final IconData icon;
    var retry = false;
    final carried = carriedWaiting == 0
        ? ''
        : ' Niżej, z poprzedniej doby, czeka na potwierdzenie: $carriedWaiting.';
    if (unfilteredCount > 0) {
      icon = Icons.filter_alt_off_outlined;
      retry = _day.fromCache;
      text = 'Brak rozkazów dla filtru „${_filter.label}" (wszystkich z tego dnia: $unfilteredCount'
          '${_day.fromCache ? ' w pamięci urządzenia — lista może być niepełna' : ''}).$carried';
    } else if (_day.fromCache) {
      icon = Icons.cloud_off;
      retry = true;
      text = 'Nie udało się pobrać listy z serwera. W pamięci urządzenia nie ma rozkazów z dnia '
          '${formatOrderDate(_date)} — to NIE znaczy, że ich nie wydano.$carried';
    } else {
      icon = Icons.inbox_outlined;
      text = 'Brak rozkazów wydanych ${formatOrderDate(_date)}.$carried';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: _CenteredState(
        key: const ValueKey('board-empty'),
        icon: icon,
        text: text,
        isError: _day.fromCache,
        actionLabel: retry ? 'Ponów' : null,
        onAction: retry ? _retry : null,
      ),
    );
  }

  List<Widget> _previousSection(DateTime previousDay, List<SpecialOrder> carried, DateTime now, AppUser issuer) {
    final scheme = Theme.of(context).colorScheme;
    final title = Padding(
      padding: const EdgeInsets.only(left: 4, top: 20, bottom: 8),
      child: Text(
        'Z poprzedniej doby (${formatOrderDate(previousDay)})',
        key: const ValueKey('board-previous-title'),
        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
      ),
    );
    final error = _previous.error;
    if (error != null) {
      return [
        title,
        _Banner(
          key: const ValueKey('board-previous-error'),
          icon: Icons.cloud_off,
          color: scheme.error,
          text: 'Nie udało się wczytać rozkazów z poprzedniej doby — mogą wśród nich być niepotwierdzone. '
              '${describeSpecialOrderLoadError(error)}',
          actionLabel: 'Ponów',
          onAction: () => setState(_previous.retry),
        ),
      ];
    }
    if (_previous.orders == null) {
      return [
        title,
        Text(
          _previous.slow
              ? 'Serwer nie odpowiada — rozkazy z poprzedniej doby jeszcze się nie wczytały.'
              : 'Sprawdzam rozkazy z poprzedniej doby…',
          style: const TextStyle(fontSize: 16),
        ),
      ];
    }
    if (carried.isEmpty) return const [];
    return [
      title,
      const Padding(
        padding: EdgeInsets.only(left: 4, bottom: 8),
        child: Text(
          'Czekające na potwierdzenie oraz potwierdzone w ciągu ostatnich 12 godzin.',
          style: TextStyle(fontSize: 16),
        ),
      ),
      for (final order in sortSpecialOrdersForBoard(carried)) _row(order, now, issuer),
    ];
  }
}

/// Jeden rozkaz na tablicy: co, komu, kiedy i co się z nim stało.
class SpecialOrderBoardRow extends StatelessWidget {
  final SpecialOrder order;
  final DateTime now;
  final VoidCallback onTap;

  const SpecialOrderBoardRow({super.key, required this.order, required this.now, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final overdue = isSpecialOrderOverdue(order, now);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      // Długo nieprzyjęty rozkaz: gruba ramka, ikona ostrzeżenia i zdanie
      // „Brak potwierdzenia od …" — nigdy sam kolor.
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: overdue ? scheme.error : Colors.transparent, width: 2),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Na szerokim ekranie stan stoi po prawej od tytułu; na telefonie
              // (albo przy powiększonej czcionce) spada pod tytuł, zamiast
              // ściskać go do kilku liter na linię.
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    // Miejsce w tytule: numeracja jest osobna dla M1, M2 i
                    // STP, więc „S nr 7" bez niego bywa dwuznaczne.
                    Text(
                      '${order.kind.code} nr ${order.number} (${order.place.code}) · poc. ${order.trainLabel}',
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                    ),
                    FittedBox(fit: BoxFit.scaleDown, child: SpecialOrderStatusChip(order.status)),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Adresat: ${order.recipientName} · '
                'wydał ${order.issuedByName}, godz. ${formatOrderTime(order.issuedAt)}',
                style: const TextStyle(fontSize: 16),
              ),
              const SizedBox(height: 4),
              _outcome(scheme, overdue),
            ],
          ),
        ),
      ),
    );
  }

  Widget _outcome(ColorScheme scheme, bool overdue) {
    switch (order.status) {
      case SpecialOrderStatus.issued:
        final waited = formatOrderWaiting(specialOrderWaiting(order, now) ?? Duration.zero);
        if (!overdue) return Text('Czeka na potwierdzenie od: $waited', style: const TextStyle(fontSize: 16));
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber_rounded, color: scheme.error),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Brak potwierdzenia od: $waited',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: scheme.error),
              ),
            ),
          ],
        );
      case SpecialOrderStatus.acknowledged:
        final at = order.acknowledgedAt;
        return Text(
          'Otrzymał ${order.acknowledgedByName}${at == null ? '' : ', godz. ${formatOrderTime(at)}'}',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        );
      case SpecialOrderStatus.revoked:
        final at = order.revokedAt;
        return Text(
          'Odwołał ${order.revokedByName}${at == null ? '' : ', godz. ${formatOrderTime(at)}'}'
          '${order.revokeReason.isEmpty ? '' : ' — ${order.revokeReason}'}',
          style: const TextStyle(fontSize: 16),
        );
    }
  }
}

class _CenteredState extends StatelessWidget {
  final IconData icon;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool isError;

  const _CenteredState({
    super.key,
    required this.icon,
    required this.text,
    this.actionLabel,
    this.onAction,
    this.isError = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: isError ? scheme.error : scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
            if (actionLabel != null) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: onAction,
                icon: const Icon(Icons.refresh),
                label: Text(actionLabel!, style: const TextStyle(fontSize: 16)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Szczegóły wydanego rozkazu: pełny dokument (ten sam tekst, który widzi
/// maszynista) i to, co wydający może z nim zrobić — odwołać albo wydać taki
/// sam innemu pociągowi. Stan odświeża się na żywo ze stanu SERWERA (zapisy
/// idą transakcjami, więc nasłuch nie pokazuje niczego, czego serwer nie
/// przyjął), a gdy połączenia nie ma — ekran mówi, że pokazuje pamięć
/// urządzenia.
class SpecialOrderDetailScreen extends StatefulWidget {
  final String orderId;

  /// Dzień rozkazu (yyyy-MM-dd) — po nim słuchamy zmian na żywo.
  final String orderDate;

  /// Rozkaz znany w chwili otwarcia (z tablicy albo świeżo wydany), żeby
  /// treść była na ekranie od razu, bez czekania na pierwszy odczyt.
  final SpecialOrder? initialOrder;
  final SpecialOrderSyncService? service;
  final ShiftRepository? shiftRepository;
  final AppUser? issuer;
  final DateTime Function()? now;

  /// Źródło płachty drużyn dla „Wydaj taki sam innemu pociągowi".
  final CrewRosterWatch? rosterWatch;

  const SpecialOrderDetailScreen({
    super.key,
    required this.orderId,
    required this.orderDate,
    this.initialOrder,
    this.service,
    this.shiftRepository,
    this.issuer,
    this.now,
    this.rosterWatch,
  });

  @override
  State<SpecialOrderDetailScreen> createState() => _SpecialOrderDetailScreenState();
}

class _SpecialOrderDetailScreenState extends State<SpecialOrderDetailScreen> {
  late final SpecialOrderSyncService _service = widget.service ?? SpecialOrderSyncService();
  late SpecialOrder? _order = widget.initialOrder;
  late final DayOrdersWatch _watch = DayOrdersWatch(_service, _onOrders);

  /// Serwer potwierdził listę dnia i tego rozkazu na niej nie ma (usunięty
  /// przez administratora). Lista z pamięci urządzenia tego nie dowodzi.
  bool _gone = false;

  /// Stan na ekranie pochodzi z nasłuchu, a nie tylko z chwili otwarcia.
  bool _live = false;

  /// Odwołanie w toku — do odpowiedzi serwera nie da się wyjść z ekranu, bo
  /// jego wynik (także błąd po kilkunastu sekundach) przepadłby niewidziany.
  bool _revoking = false;

  /// Pewny błąd odwołania (nic nie zapisano).
  String? _revokeError;

  /// Odwołanie bez odpowiedzi serwera — nie wiadomo, czy doszło.
  bool _revokeUnknown = false;

  /// Powód z nieudanej próby — „Ponów" nie każe wpisywać go drugi raz.
  String _pendingReason = '';

  /// Serwer przyjął odwołanie, ale nasłuch jeszcze nie pokazał „Odwołany".
  /// Do tej chwili nie pokazujemy przycisku „Odwołaj rozkaz" — obok
  /// komunikatu „Serwer przyjął odwołanie" mówiłby, że rozkaz nadal
  /// obowiązuje.
  bool _revokeAccepted = false;

  /// Kto (uid) wysłał odwołanie z tego ekranu. Gdy serwer pokaże odwołanie
  /// podpisane przez kogoś innego, nasze (z powodem) nie zostało zapisane —
  /// i ekran musi to powiedzieć, a nie udawać, że przyjęto nasz podpis.
  String? _revokeSentBy;

  /// Bieżący stan rozkazu dla otwartego okna odwołania — potwierdzenie albo
  /// odwołanie, które przyjdzie przy otwartym oknie, ma się w nim pojawić.
  late final ValueNotifier<SpecialOrder?> _liveOrder = ValueNotifier(widget.initialOrder);
  Timer? _ticker;

  DateTime _now() => (widget.now ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _watch.watch(widget.orderDate);
    _ticker = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _watch.dispose();
    _ticker?.cancel();
    _liveOrder.dispose();
    super.dispose();
  }

  void _onOrders() {
    if (!mounted) return;
    setState(() {
      final orders = _watch.orders;
      if (orders == null) return;
      SpecialOrder? found;
      for (final o in orders) {
        if (o.id == widget.orderId) found = o;
      }
      _live = true;
      _gone = found == null && _watch.serverOrders != null;
      if (found != null) {
        _order = found;
        _liveOrder.value = found;
        // Odwołanie jednak doszło (np. po przekroczeniu limitu czasu) —
        // komunikat o nieznanym wyniku albo o błędzie przestał być prawdą.
        if (found.status == SpecialOrderStatus.revoked) {
          _revokeError = null;
          _revokeUnknown = false;
          _revokeAccepted = false;
        }
      }
    });
  }

  Future<void> _revoke(SpecialOrder order, AppUser issuer, {String? reason}) async {
    if (_revoking) return;
    final chosen = reason ??
        await showDialog<String>(
          context: context,
          builder: (_) => _RevokeDialog(order: order, issuer: issuer, live: _liveOrder),
        );
    if (chosen == null || !mounted || _revoking) return;
    final current = _order;
    if (current != null && current.status == SpecialOrderStatus.revoked) {
      // Odwołał go ktoś w czasie, gdy okno było otwarte. Zapis „przeszedłby"
      // bez niczego (jądro nie odwołuje drugi raz), a powód i podpis
      // przepadłyby po cichu — mówimy to wprost i niczego nie wysyłamy.
      final at = current.revokedAt;
      setState(() {
        _revokeUnknown = false;
        _revokeError = null;
      });
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            'Rozkaz ${specialOrderLabel(current)} odwołał już ${current.revokedByName}'
            '${at == null ? '' : ' o ${formatOrderTime(at)}'} — Twoje odwołanie nie zostało zapisane.',
            style: const TextStyle(fontSize: 16),
          ),
        ),
      );
      return;
    }
    setState(() {
      _revoking = true;
      _revokeError = null;
      _revokeUnknown = false;
      _pendingReason = chosen;
      _revokeSentBy = issuer.uid;
    });
    try {
      // Ponowienie po nieznanym wyniku jest bezpieczne: już odwołany rozkaz
      // nie jest odwoływany drugi raz.
      await _service.revoke(
        order.id,
        // Reguły przyjmują odwołanie wyłącznie podpisane własnym uid.
        byUid: issuer.uid,
        byName: specialOrderIssuerName(issuer),
        at: _now(),
        reason: chosen.trim(),
      );
      if (!mounted) return;
      setState(() {
        _revoking = false;
        _revokeAccepted = _order?.status != SpecialOrderStatus.revoked;
      });
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            'Serwer przyjął odwołanie rozkazu ${specialOrderLabel(order)}',
            style: const TextStyle(fontSize: 16),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _revoking = false;
        // Nasłuch zdążył już pokazać „Odwołany" — stan serwera jest znany.
        if (_order?.status == SpecialOrderStatus.revoked && _watch.serverOrders != null) return;
        if (specialOrderWriteOutcomeUnknown(e)) {
          _revokeUnknown = true;
        } else {
          _revokeError = describeSpecialOrderError(e);
        }
      });
    }
  }

  void _issueSame(SpecialOrder order, AppUser issuer) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SpecialOrderIssueScreen(
          service: _service,
          shiftRepository: widget.shiftRepository,
          issuer: issuer,
          now: widget.now,
          copyFrom: order,
          initialPlace: order.place,
          rosterWatch: widget.rosterWatch,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final issuer = resolveSpecialOrderIssuer(context, widget.issuer);
    final allowed = issuer != null && issuer.can(Capability.issueSpecialOrders);
    final order = _order;
    return PopScope(
      canPop: !_revoking,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text(
              'Trwa odwołanie rozkazu — poczekaj na odpowiedź serwera.',
              style: TextStyle(fontSize: 16),
            ),
          ),
        );
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(order == null ? 'Rozkaz szczególny' : 'Rozkaz ${specialOrderLabel(order)}'),
        ),
        body: !allowed ? const SpecialOrdersNoAccess() : _body(order, issuer),
      ),
    );
  }

  Widget _body(SpecialOrder? order, AppUser issuer) {
    final loadError = _watch.error;
    if (order == null || _gone) {
      if (loadError != null) {
        return _CenteredState(
          key: const ValueKey('detail-load-error'),
          icon: Icons.cloud_off,
          text: describeSpecialOrderLoadError(loadError),
          actionLabel: 'Ponów',
          onAction: () => setState(_watch.retry),
          isError: true,
        );
      }
      if (_gone) {
        return const _CenteredState(
          key: ValueKey('detail-gone'),
          icon: Icons.search_off,
          text: 'Tego rozkazu nie ma już w bazie.',
        );
      }
      return const Center(child: CircularProgressIndicator());
    }

    final scheme = Theme.of(context).colorScheme;
    final revoked = order.status == SpecialOrderStatus.revoked;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (loadError != null)
                _Banner(
                  key: const ValueKey('detail-refresh-error'),
                  icon: Icons.cloud_off,
                  color: scheme.error,
                  text: 'Nie udało się odświeżyć stanu rozkazu (brak sieci?). Stan poniżej może być nieaktualny.',
                  actionLabel: 'Ponów',
                  onAction: () => setState(_watch.retry),
                )
              else ...[
                if (_watch.fromCache) ...[
                  const _Banner(
                    key: ValueKey('detail-offline'),
                    icon: Icons.cloud_off,
                    color: Colors.orange,
                    text: kSpecialOrdersOfflineNotice,
                  ),
                  const SizedBox(height: 8),
                ],
                _statusBanner(order, scheme),
              ],
              const SizedBox(height: 8),
              SpecialOrderDocument(order),
              const SizedBox(height: 12),
              if (_revoking) ...[
                _Banner(
                  key: const ValueKey('revoke-pending'),
                  icon: Icons.hourglass_top,
                  color: scheme.primary,
                  busy: true,
                  text: 'Odwołuję rozkaz… (czekam na potwierdzenie serwera)',
                ),
                const SizedBox(height: 12),
              ] else if (_revokeAccepted && !revoked) ...[
                _Banner(
                  key: const ValueKey('revoke-accepted'),
                  icon: Icons.cloud_done_outlined,
                  color: scheme.primary,
                  text: 'Serwer przyjął odwołanie — czekam, aż stan rozkazu się odświeży.',
                ),
                const SizedBox(height: 12),
              ] else if (_revokeUnknown && !revoked) ...[
                _Banner(
                  key: const ValueKey('revoke-unknown'),
                  icon: Icons.help_outline,
                  color: scheme.error,
                  text: 'Nie wiadomo, czy rozkaz został odwołany — serwer nie odpowiedział w czasie (brak sieci?). '
                      'Ponowienie jest bezpieczne: rozkaz nie zostanie odwołany drugi raz.',
                  actionLabel: 'Sprawdź i ponów',
                  onAction: () => _revoke(order, issuer, reason: _pendingReason),
                ),
                const SizedBox(height: 12),
              ] else if (_revokeError != null && !revoked) ...[
                _Banner(
                  key: const ValueKey('revoke-error'),
                  icon: Icons.error_outline,
                  color: scheme.error,
                  text: 'Rozkaz NIE został odwołany. ${_revokeError!}',
                  actionLabel: 'Ponów odwołanie',
                  onAction: () => _revoke(order, issuer, reason: _pendingReason),
                ),
                const SizedBox(height: 12),
              ] else if (revoked && _revokeSentBy != null && order.revokedByUid != _revokeSentBy) ...[
                _Banner(
                  key: const ValueKey('revoke-by-other'),
                  icon: Icons.info_outline,
                  color: scheme.error,
                  text: 'Rozkaz odwołał wcześniej ${order.revokedByName} — Twoje odwołanie (podpis i powód) '
                      'nie zostało zapisane.',
                ),
                const SizedBox(height: 12),
              ] else if (!revoked)
                OutlinedButton.icon(
                  key: const ValueKey('revoke-order'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 56),
                    foregroundColor: scheme.error,
                    side: BorderSide(color: scheme.error),
                  ),
                  onPressed: () => _revoke(order, issuer),
                  icon: const Icon(Icons.block),
                  label: const Text('Odwołaj rozkaz', style: TextStyle(fontSize: 16)),
                ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                key: const ValueKey('issue-same'),
                style: FilledButton.styleFrom(minimumSize: const Size(48, 56)),
                onPressed: _revoking ? null : () => _issueSame(order, issuer),
                icon: const Icon(Icons.copy_all),
                label: const Text('Wydaj taki sam innemu pociągowi', style: TextStyle(fontSize: 16)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Duży, jednoznaczny stan nad dokumentem — ikona i zdanie, nie sam kolor.
  /// Po wydaniu rozkazu wydający patrzy właśnie tutaj.
  Widget _statusBanner(SpecialOrder order, ColorScheme scheme) {
    final style = specialOrderStatusStyle(order.status);
    final now = _now();
    switch (order.status) {
      case SpecialOrderStatus.issued:
        final waited = formatOrderWaiting(specialOrderWaiting(order, now) ?? Duration.zero);
        final overdue = isSpecialOrderOverdue(order, now);
        return _Banner(
          key: const ValueKey('order-status'),
          icon: overdue ? Icons.warning_amber_rounded : style.icon,
          color: overdue ? scheme.error : style.color,
          text: overdue
              ? 'Brak potwierdzenia od: $waited. ${order.recipientName} nie potwierdził jeszcze rozkazu.'
              : '${_live ? '' : 'Wydany. '}Czeka na potwierdzenie — ${order.recipientName}, od: $waited.',
        );
      case SpecialOrderStatus.acknowledged:
        return _Banner(
          key: const ValueKey('order-status'),
          icon: style.icon,
          color: style.color,
          text: specialOrderAcknowledgedMessage(order),
        );
      case SpecialOrderStatus.revoked:
        final at = order.revokedAt;
        return _Banner(
          key: const ValueKey('order-status'),
          icon: style.icon,
          color: style.color,
          text: 'Odwołany przez ${order.revokedByName}${at == null ? '' : ' o ${formatOrderTime(at)}'}. '
              'Treść zostaje do wglądu u obu stron.',
        );
    }
  }
}

class _Banner extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;
  final String? actionLabel;
  final IconData actionIcon;
  final VoidCallback? onAction;

  /// Zamiast ikony — kółko postępu (operacja w toku).
  final bool busy;

  const _Banner({
    super.key,
    required this.icon,
    required this.color,
    required this.text,
    this.actionLabel,
    this.actionIcon = Icons.refresh,
    this.onAction,
    this.busy = false,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      // Zmiana stanu (np. „potwierdzony") ma być odczytana przez czytnik
      // ekranu bez przenoszenia fokusu.
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          border: Border.all(color: color, width: 2),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (busy)
                  const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3))
                else
                  Icon(icon, color: color, size: 28),
                const SizedBox(width: 12),
                Expanded(child: Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600))),
              ],
            ),
            if (actionLabel != null) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: onAction,
                icon: Icon(actionIcon),
                label: Text(actionLabel!, style: const TextStyle(fontSize: 16)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Potwierdzenie odwołania z opcjonalnym powodem. Zwraca powód (może być
/// pusty) albo `null`, gdy wydający się rozmyślił.
///
/// Pokazuje miejsce, pociąg, adresata i wydającego — numeracja jest osobna
/// dla M1/M2/STP, więc sam numer nie wystarcza — i ostrzega, gdy odwołuje się
/// cudzy albo już potwierdzony rozkaz.
class _RevokeDialog extends StatefulWidget {
  final SpecialOrder order;
  final AppUser issuer;

  /// Bieżący stan rozkazu z nasłuchu — okno przebudowuje się, gdy maszynista
  /// potwierdzi albo ktoś inny odwoła rozkaz, zanim wydający zatwierdzi.
  final ValueListenable<SpecialOrder?> live;

  const _RevokeDialog({required this.order, required this.issuer, required this.live});

  @override
  State<_RevokeDialog> createState() => _RevokeDialogState();
}

class _RevokeDialogState extends State<_RevokeDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<SpecialOrder?>(
        valueListenable: widget.live,
        builder: (context, live, _) => _dialog(context, live ?? widget.order),
      );

  Widget _dialog(BuildContext context, SpecialOrder order) {
    final scheme = Theme.of(context).colorScheme;
    final alreadyRevoked = order.status == SpecialOrderStatus.revoked;
    final revokedAt = order.revokedAt;
    Widget line(String label, String value) => Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: '$label: '),
                TextSpan(text: value, style: const TextStyle(fontWeight: FontWeight.bold)),
              ],
            ),
            style: const TextStyle(fontSize: 16),
          ),
        );
    Widget warning(Key key, String text) => Padding(
          key: key,
          padding: const EdgeInsets.only(top: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(child: Text(text, style: TextStyle(fontSize: 16, color: scheme.error))),
            ],
          ),
        );
    final station = order.station.isEmpty ? '' : ', stacja ${order.station}';
    final ackAt = order.acknowledgedAt;
    return AlertDialog(
      title: Text('Odwołać rozkaz ${specialOrderLabel(order)}?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            line('Miejsce', '${order.place.code}$station'),
            line('Pociąg', order.trainLabel),
            line('Adresat', order.recipientName),
            line('Wydał', '${order.issuedByName}, godz. ${formatOrderTime(order.issuedAt)}'),
            if (order.issuedByUid != widget.issuer.uid)
              warning(
                const ValueKey('revoke-warn-other-issuer'),
                'Ten rozkaz wydał ${order.issuedByName}, nie Ty. Odwołanie podpiszesz swoim nazwiskiem '
                '(${specialOrderIssuerName(widget.issuer)}) — upewnij się, że to uzgodnione.',
              ),
            if (order.status == SpecialOrderStatus.acknowledged)
              warning(
                const ValueKey('revoke-warn-acknowledged'),
                'Maszynista ${order.acknowledgedByName} już potwierdził ten rozkaz'
                '${ackAt == null ? '' : ' (godz. ${formatOrderTime(ackAt)})'} i może jechać według niego — '
                'odwołanie przekaż mu także przez radio.',
              ),
            if (alreadyRevoked)
              warning(
                const ValueKey('revoke-warn-already-revoked'),
                'Rozkaz odwołał już ${order.revokedByName}'
                '${revokedAt == null ? '' : ' (godz. ${formatOrderTime(revokedAt)})'} — nie ma czego odwoływać.',
              ),
            const SizedBox(height: 12),
            const Text(
              'Maszynista zobaczy, że rozkaz jest odwołany. Odwołania nie da się cofnąć — '
              'treść zostaje do wglądu u obu stron.',
              style: TextStyle(fontSize: 16),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('revoke-reason'),
              controller: _reason,
              textCapitalization: TextCapitalization.sentences,
              maxLength: 200,
              style: const TextStyle(fontSize: 16),
              decoration: const InputDecoration(
                labelText: 'Powód (opcjonalnie)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Nie odwołuj', style: TextStyle(fontSize: 16)),
        ),
        FilledButton(
          key: const ValueKey('revoke-confirm'),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: alreadyRevoked ? null : () => Navigator.of(context).pop(_reason.text),
          child: const Text('Odwołaj rozkaz', style: TextStyle(fontSize: 16)),
        ),
      ],
    );
  }
}

/// Przejście do szczegółów rozkazu — z tablicy albo z ekranu wydawania (tam
/// w miejsce formularza, żeby „wstecz" nie wracało do wypełnionego druku, z
/// którego dałoby się wydać ten sam rozkaz drugi raz).
Route<void> specialOrderDetailRoute({
  required SpecialOrder order,
  required SpecialOrderSyncService service,
  ShiftRepository? shiftRepository,
  AppUser? issuer,
  DateTime Function()? now,
  CrewRosterWatch? rosterWatch,
}) =>
    MaterialPageRoute<void>(
      builder: (_) => SpecialOrderDetailScreen(
        orderId: order.id,
        orderDate: order.orderDate,
        initialOrder: order,
        service: service,
        shiftRepository: shiftRepository,
        issuer: issuer,
        now: now,
        rosterWatch: rosterWatch,
      ),
    );
