import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/capability.dart';
import '../models/crew_roster.dart';
import '../models/line_closure.dart';
import '../models/line_speed_restriction.dart';
import '../models/machinist_authorization.dart';
import '../models/shift.dart';
import '../models/staff_position.dart';
import '../providers/auth_provider.dart';
import '../providers/checklist_provider.dart';
import '../providers/directory_provider.dart';
import '../providers/incident_provider.dart';
import '../providers/line_closure_provider.dart';
import '../providers/line_speed_restriction_provider.dart';
import '../providers/shift_provider.dart';
import '../providers/special_order_provider.dart';
import '../services/admin_service.dart';
import '../services/app_settings_service.dart';
import '../services/auth_service.dart';
import '../services/crew_roster_sync_service.dart';
import '../services/app_notification_service.dart';
import '../services/shift_reminder_scheduler.dart';
import '../services/team_shift_hours_service.dart';
import '../utils/external_launch.dart';
import '../utils/roster_codes.dart';
import '../utils/shift_visibility.dart';
import '../widgets/stp_trip_picker.dart';
import 'admin_panel_screen.dart';
import 'authorizations_screen.dart';
import 'checklist_screen.dart';
import 'directory_screen.dart';
import 'duty_roster_screen.dart';
import 'exam_setup_screen.dart';
import 'incident_form_screen.dart';
import 'incident_list_screen.dart';
import 'instructor_reports_screen.dart';
import 'line_closures_screen.dart';
import 'line_speed_restrictions_screen.dart';
import 'metro_geometry_map_screen.dart';
import 'my_authorizations_screen.dart';
import 'my_shifts_screen.dart';
import 'my_special_orders_screen.dart';
import 'profile_screen.dart';
import 'punctuality_clock_screen.dart';
import 'relief_break_planner_screen.dart';
import 'rolling_stock_logbooks_screen.dart';
import 'roster_screen.dart';
import 'schedules_screen.dart';
import 'shift_checklist_gate_screen.dart';
import 'shift_report_screen.dart';
import 'special_orders_board_screen.dart';
import 'start_shift_screen.dart';
import 'traffic_situation_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const _weekdayNames = [
    'Poniedziałek',
    'Wtorek',
    'Środa',
    'Czwartek',
    'Piątek',
    'Sobota',
    'Niedziela',
  ];

  Timer? _clockTimer;
  DateTime _now = DateTime.now();
  List<MachinistAuthorization> _expiringSoon = const [];
  _HandoverInfo? _handover;

  static const _lines = ['M1', 'M2'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final auth = context.read<AuthProvider>();
      final appUser = auth.appUser;
      if (appUser != null) {
        context.read<ShiftProvider>().loadActiveShift(appUser.uid);
        // Autoryzacje dotyczą jazdy — konto przeniesione na stanowisko bez
        // jazdy zachowuje je w dokumencie, ale ostrzeżenie o wygasaniu
        // prowadziłoby do ekranu, którego kafelka już nie ma.
        if (appUser.can(Capability.drive)) _loadExpiringAuthorizations(appUser);
        _loadHandover(appUser);
        ShiftReminderScheduler().refresh(appUser);
        // Dopiero tu znamy tożsamość zgłaszającego — zgłoszenia zapisane
        // offline (albo przed zalogowaniem) czekały w SQLite na wypchnięcie.
        context.read<IncidentProvider>().syncPendingFor(appUser.uid, appUser.displayName);
      }
    });
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Ograniczenia dotyczą konkretnej linii — nasłuch przełącza się razem z
    // linią aktywnej służby (albo wyłącza, gdy nikt nie jest na służbie).
    // Sam watchLine jest no-opem, gdy linia się nie zmieniła, więc częste
    // odpalanie tego (przy każdej zmianie ShiftProvider, nie tylko linii)
    // jest tanie.
    //
    // Odroczone do addPostFrameCallback — watchLine woła notifyListeners
    // NATYCHMIAST (patrz LineSpeedRestrictionProvider/LineClosureProvider),
    // a didChangeDependencies leci w trakcie fazy budowania. Gdy linia
    // faktycznie się zmienia (np. null -> "M1" przy starcie służby, albo
    // "M1" -> null przy jej ZAKOŃCZENIU), to natychmiastowe powiadomienie
    // próbowało przebudować zależne widgety W TRAKCIE budowania HomeScreen,
    // co Flutter zgłasza jako "setState() or markNeedsBuild() called during
    // build" — realnie zaobserwowany efekt: kończenie służby urywało się w
    // tym momencie, zanim doszło do właściwego zapisu zakończenia.
    final lineName = context.read<ShiftProvider>().activeShift?.lineName;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<LineSpeedRestrictionProvider>().watchLine(lineName);
      context.read<LineClosureProvider>().watchLine(lineName);
    });
  }

  /// Sprawdza WŁASNE autoryzacje względem progu ostrzeżenia ustawionego przez
  /// administratora (patrz AppSettingsService) — jeśli któraś kończy się w
  /// tym okresie (albo już wygasła), pokazuje baner na górze ekranu i próbuje
  /// pokazać powiadomienie (patrz app_notification_service.dart — na web to
  /// nie jest prawdziwy push w tle, tylko przy otwarciu apki; na
  /// iOS/Androidzie prawdziwe powiadomienie lokalne).
  Future<void> _loadExpiringAuthorizations(AppUser appUser) async {
    try {
      final days = await AppSettingsService().getAuthorizationWarningDays();
      if (!mounted) return;
      final now = DateTime.now();
      final expiring =
          appUser.authorizations
              .where((a) => a.expiresAt.difference(now).inDays <= days)
              .toList()
            ..sort((a, b) => a.expiresAt.compareTo(b.expiresAt));
      if (!mounted) return;
      setState(() => _expiringSoon = expiring);
      if (expiring.isEmpty) return;

      final dateFormat = DateFormat('dd.MM.yyyy');
      final body = expiring
          .map(
            (a) => a.isExpired
                ? '${a.type.label}: wygasła ${dateFormat.format(a.expiresAt)}'
                : '${a.type.label}: do ${dateFormat.format(a.expiresAt)}',
          )
          .join(', ');
      await AppNotificationService().show(
        title: 'Kończąca się autoryzacja',
        body: body,
      );
    } catch (_) {
      // Brak sieci/dostępu — baner po prostu się nie pokaże.
    }
  }

  /// Szuka przydziału tej osoby (po numerze służbowym) na płachcie
  /// którejkolwiek linii i pokazuje baner TYLKO w oknie czasowym wokół
  /// zmiany (patrz shift_visibility.dart): od [TeamShiftHoursSettings] dla
  /// jej drużyny — leadTime przed startem do endGrace po końcu. Drużyna bez
  /// skonfigurowanych godzin (patrz TeamShiftHoursService) działa po
  /// staremu — baner pokazuje się zawsze, gdy jest dzisiejszy przydział.
  ///
  /// Trzy przebiegi po dacie płachty, bo okno może już być otwarte dla
  /// jutrzejszej zmiany I (sprawdzane późnym wieczorem) albo dalej otwarte
  /// dla wczorajszej nocnej zmiany III (sprawdzane po północy):
  /// 1. dziś — jedyny przebieg z zachowaniem starego zachowania dla
  ///    nieskonfigurowanych drużyn (żeby nie było niejednoznaczności między
  ///    trzema dniami, gdy nie ma czym rozstrzygnąć, który pokazać),
  /// 2. jutro — tylko skonfigurowane drużyny (wyprzedzenie już otwarte),
  /// 3. wczoraj — tylko skonfigurowane drużyny (nocna zmiana w okresie
  ///    karencji po końcu).
  ///
  /// Poprzednik/następca liczony tak jak dawniej: dla zmiany I poprzednik to
  /// zmiana III tej samej drużyny z DNIA POPRZEDNIEGO (względem daty
  /// znalezionej płachty, nie zawsze "dziś"); dla zmiany III następca to
  /// zmiana I z DNIA NASTĘPNEGO.
  Future<void> _loadHandover(AppUser appUser) async {
    if (appUser.serviceNumber.isEmpty) return;
    try {
      final crewSync = CrewRosterSyncService();
      final hoursSettings = await TeamShiftHoursService().get();
      final now = DateTime.now();
      final dateFormat = DateFormat('yyyy-MM-dd');
      final todayKey = dateFormat.format(now);
      final tomorrowKey = dateFormat.format(
        now.add(const Duration(days: 1)),
      );
      final yesterdayKey = dateFormat.format(
        now.subtract(const Duration(days: 1)),
      );

      // Przebieg 1: dziś — jedyny z fallbackiem dla nieskonfigurowanych drużyn.
      for (final line in _lines) {
        if (!mounted) return;
        final roster = await crewSync.get(line: line, date: todayKey);
        if (roster == null) continue;
        final match = _matchRosterShift(roster, appUser.serviceNumber);
        if (match == null) continue;
        final hours = hoursSettings
            .forTeamNumber(arabicNumberForTeamId(match.team.id))
            ?.forShift(match.myShift);
        if (hours == null ||
            shiftVisibilityWindow(
              rosterDateKey: todayKey,
              hours: hours,
            ).contains(now)) {
          await _buildAndSetHandover(
            crewSync,
            line,
            todayKey,
            match.team,
            match.myShift,
          );
          return;
        }
      }

      // Przebieg 2: jutro — wyprzedzenie zmiany I już otwarte dziś wieczorem.
      for (final line in _lines) {
        if (!mounted) return;
        final roster = await crewSync.get(line: line, date: tomorrowKey);
        if (roster == null) continue;
        final match = _matchRosterShift(roster, appUser.serviceNumber);
        if (match == null) continue;
        final hours = hoursSettings
            .forTeamNumber(arabicNumberForTeamId(match.team.id))
            ?.forShift(match.myShift);
        if (hours == null) continue;
        if (shiftVisibilityWindow(
          rosterDateKey: tomorrowKey,
          hours: hours,
        ).contains(now)) {
          await _buildAndSetHandover(
            crewSync,
            line,
            tomorrowKey,
            match.team,
            match.myShift,
          );
          return;
        }
      }

      // Przebieg 3: wczoraj — nocna zmiana III wciąż w karencji po końcu.
      for (final line in _lines) {
        if (!mounted) return;
        final roster = await crewSync.get(line: line, date: yesterdayKey);
        if (roster == null) continue;
        final match = _matchRosterShift(roster, appUser.serviceNumber);
        if (match == null) continue;
        final hours = hoursSettings
            .forTeamNumber(arabicNumberForTeamId(match.team.id))
            ?.forShift(match.myShift);
        if (hours == null) continue;
        if (shiftVisibilityWindow(
          rosterDateKey: yesterdayKey,
          hours: hours,
        ).contains(now)) {
          await _buildAndSetHandover(
            crewSync,
            line,
            yesterdayKey,
            match.team,
            match.myShift,
          );
          return;
        }
      }
    } catch (_) {
      // Brak sieci/dostępu — po prostu nie pokażemy wyciągu z płachty.
    }
  }

  /// Szuka w płachcie drużyny, w której dana osoba (po numerze służbowym)
  /// jest wpisana jako maszynista albo kursant, wraz z numerem zmiany
  /// (1/2/3) w której ją znaleziono.
  ({CrewTeam team, int myShift})? _matchRosterShift(
    CrewRoster roster,
    String serviceNumber,
  ) {
    for (final team in roster.teams) {
      final shifts = {1: team.shift1, 2: team.shift2, 3: team.shift3};
      for (final entry in shifts.entries) {
        if (entry.value.machinistEvidenceNumber == serviceNumber ||
            entry.value.traineeEvidenceNumber == serviceNumber) {
          return (team: team, myShift: entry.key);
        }
      }
    }
    return null;
  }

  Future<void> _buildAndSetHandover(
    CrewRosterSyncService crewSync,
    String line,
    String rosterDateKey,
    CrewTeam team,
    int myShift,
  ) async {
    final dateFormat = DateFormat('yyyy-MM-dd');
    final rosterDate = dateFormat.parse(rosterDateKey);
    String? predName;
    String? predNumber;
    String? succName;
    String? succNumber;

    if (myShift == 1) {
      final prevKey = dateFormat.format(
        rosterDate.subtract(const Duration(days: 1)),
      );
      final prevRoster = await crewSync.get(line: line, date: prevKey);
      CrewTeam? pTeam;
      for (final t in prevRoster?.teams ?? const <CrewTeam>[]) {
        if (t.id == team.id) {
          pTeam = t;
          break;
        }
      }
      if (pTeam != null && pTeam.shift3.machinistName.isNotEmpty) {
        predName = pTeam.shift3.machinistName;
        predNumber = pTeam.shift3.machinistEvidenceNumber;
      }
      if (team.shift2.machinistName.isNotEmpty) {
        succName = team.shift2.machinistName;
        succNumber = team.shift2.machinistEvidenceNumber;
      }
    } else if (myShift == 2) {
      if (team.shift1.machinistName.isNotEmpty) {
        predName = team.shift1.machinistName;
        predNumber = team.shift1.machinistEvidenceNumber;
      }
      if (team.shift3.machinistName.isNotEmpty) {
        succName = team.shift3.machinistName;
        succNumber = team.shift3.machinistEvidenceNumber;
      }
    } else {
      if (team.shift2.machinistName.isNotEmpty) {
        predName = team.shift2.machinistName;
        predNumber = team.shift2.machinistEvidenceNumber;
      }
      final nextKey = dateFormat.format(
        rosterDate.add(const Duration(days: 1)),
      );
      final nextRoster = await crewSync.get(line: line, date: nextKey);
      CrewTeam? nTeam;
      for (final t in nextRoster?.teams ?? const <CrewTeam>[]) {
        if (t.id == team.id) {
          nTeam = t;
          break;
        }
      }
      if (nTeam != null && nTeam.shift1.machinistName.isNotEmpty) {
        succName = nTeam.shift1.machinistName;
        succNumber = nTeam.shift1.machinistEvidenceNumber;
      }
    }

    if (!mounted) return;
    setState(() {
      _handover = _HandoverInfo(
        teamId: team.id,
        lineName: line,
        myShift: myShift,
        obiegAndTrain: team.obiegAndTrain,
        predecessorName: predName,
        predecessorEvidenceNumber: predNumber,
        successorName: succName,
        successorEvidenceNumber: succNumber,
      );
    });
  }

  String _romanShift(int shift) => switch (shift) {
    1 => 'I',
    2 => 'II',
    _ => 'III',
  };

  /// Obieg/pociąg z płachty do wyświetlenia w wyciągu zmiany — "Jeszcze
  /// Nieznany" dla części, których instruktor jeszcze nie uzupełnił.
  String _obiegTrainLabel(String obiegAndTrain) {
    final obieg = obiegPart(obiegAndTrain);
    final train = trainPart(obiegAndTrain);
    final obiegLabel = obieg.isEmpty ? 'Jeszcze Nieznany' : obieg;
    final trainLabel = train.isEmpty ? 'Jeszcze Nieznany' : train;
    return 'Obieg $obiegLabel · Pociąg $trainLabel';
  }

  /// Pokazuje numer telefonu osoby z wyciągu płachty (poprzednik/następca) z
  /// opcją zadzwonienia albo napisania SMS-a — numer szukany w spisie
  /// telefonów po numerze ewidencyjnym.
  Future<void> _showContactActions(String name, String evidenceNumber) async {
    final directory = context.read<DirectoryProvider>();
    if (directory.contacts.isEmpty) await directory.loadContacts();
    if (!mounted) return;
    final contact = evidenceNumber.isEmpty
        ? null
        : directory.findByEvidenceNumber(evidenceNumber);
    if (contact == null || contact.mobile.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Brak numeru telefonu dla $name')));
      return;
    }
    final mobile = contact.mobile;
    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(name), subtitle: Text(mobile)),
            ListTile(
              leading: const Icon(Icons.call),
              title: const Text('Zadzwoń'),
              onTap: () {
                Navigator.pop(context);
                _launchOrNotify(contactTelUri(mobile), 'Nie udało się otworzyć telefonu');
              },
            ),
            ListTile(
              leading: const Icon(Icons.sms),
              title: const Text('SMS'),
              onTap: () {
                Navigator.pop(context);
                _launchOrNotify(contactSmsUri(mobile), 'Nie udało się otworzyć SMS-ów');
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    super.dispose();
  }

  String get _headerDateTimeLabel {
    final weekday = _weekdayNames[_now.weekday - 1];
    final date = DateFormat('dd.MM.yyyy').format(_now);
    final time = DateFormat('HH:mm').format(_now);
    return '$weekday, $date · $time';
  }

  Future<void> _endShift(ShiftProvider shiftProvider) async {
    final activeLineName = shiftProvider.activeShift?.lineName;
    // Kto pełnił tę służbę w swojej funkcji (instruktor, inspektor, mistrz
    // płacht…), a nie jako maszynista, nie jeździł pociągiem, więc checklisty
    // przed/po jeździe go nie dotyczą — pomijamy ekran całkiem, zamiast
    // tylko chować go za przyciskiem "pomiń".
    final isDriverShift = shiftProvider.activeShift?.isDriverShift ?? false;

    Map<String, int>? checklistResult;
    if (isDriverShift) {
      checklistResult = await Navigator.push<Map<String, int>>(
        context,
        MaterialPageRoute(
          builder: (_) => const ShiftChecklistGateScreen(
            category: 'po_jezdzie',
            title: 'Po zakończeniu służby',
            ctaLabel: 'Zakończ zmianę',
          ),
        ),
      );
      if (!mounted || checklistResult == null) return;
    }
    if (!mounted) return;

    // Krok „wyjazdy na STP" od razu odświeża wskazanym osobom autoryzację
    // STP (patrz _recordStpTrips) — to zapis cudzych autoryzacji, więc pytamy
    // o to uprawnienie, a nie o stanowisko. Niezależnie od tego, jako kto
    // pełniona była służba — tak jak dotąd u instruktora jadącego w
    // zastępstwie.
    final appUser = context.read<AuthProvider>().appUser;
    final canRecordStpTrips =
        appUser?.can(Capability.manageAuthorizations) ?? false;
    String? instructorNotes;
    if (canRecordStpTrips && activeLineName != null) {
      if (!mounted) return;
      instructorNotes = await _recordStpTrips(
        lineName: activeLineName,
        shiftStartedAt: shiftProvider.activeShift?.startedAt ?? DateTime.now(),
      );
    }
    if (!mounted) return;

    final ended = await shiftProvider.endShift(
      postChecklistDone: checklistResult?['done'],
      postChecklistTotal: checklistResult?['total'],
      instructorNotes: instructorNotes,
    );
    if (!mounted) return;

    if (ended != null) {
      await context.read<ChecklistProvider>().resetForNewShiftCycle();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Zmiana zakończona — raport gotowy')),
      );
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => ShiftReportScreen(shift: ended)),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            shiftProvider.errorMessage ?? 'Nie udało się zakończyć zmiany',
          ),
        ),
      );
    }
  }

  /// Tylko dla osób zarządzających autoryzacjami
  /// (Capability.manageAuthorizations), przy zakończeniu WŁASNEJ służby —
  /// wybór osób z dzisiejszej płachty (drużyny + stacje manewrowe) danej
  /// linii, które wyjeżdżały na STP. W przeciwieństwie do wolnego tekstu
  /// każdy wybór jest od razu powiązany z realnym numerem ewidencyjnym, więc
  /// od razu odświeżamy tej osobie autoryzację STP (jeśli ma konto w
  /// aplikacji) — nie tylko dopisujemy notatkę do raportu.
  Future<String?> _recordStpTrips({
    required String lineName,
    required DateTime shiftStartedAt,
  }) async {
    // Płachta DNIA ROZPOCZĘCIA służby, nie dzisiejsza: instruktor kończący
    // III zmianę po północy (typowo 00:30–02:00) dostawałby obsadę
    // jutrzejszego dnia — innych ludzi niż ci, którzy tej nocy faktycznie
    // wyjeżdżali na STP, więc nie dało się ich zaznaczyć i autoryzacja STP
    // nie była odświeżana. Ten sam klucz, którym ShiftProvider śledzi
    // płachtę bieżącej służby.
    final dateKey = DateFormat('yyyy-MM-dd').format(shiftStartedAt);
    final selected = await showStpTripPicker(
      context,
      lineName: lineName,
      date: dateKey,
    );
    if (selected == null || selected.isEmpty) return null;
    if (!mounted) return null;

    final linked = selected.where((c) => c.evidenceNumber.isNotEmpty).toList();
    if (linked.isNotEmpty) {
      try {
        final adminService = AdminService();
        final currentUid = context.read<AuthProvider>().appUser?.uid ?? '';
        final users = await adminService.listUsers();
        final byServiceNumber = {
          for (final u in users)
            if (u.serviceNumber.isNotEmpty) u.serviceNumber: u,
        };
        for (final candidate in linked) {
          final user = byServiceNumber[candidate.evidenceNumber];
          if (user == null) continue;
          final updated = [
            for (final a in user.authorizations)
              if (a.type != AuthorizationType.stp) a,
            MachinistAuthorization(
              type: AuthorizationType.stp,
              lastRideAt: DateTime.now(),
              updatedBy: currentUid,
            ),
          ];
          await adminService.updateAuthorizations(user.uid, updated);
        }
      } catch (_) {
        // Brak sieci/dostępu — nazwiska i tak trafią do raportu poniżej,
        // autoryzacje da się odświeżyć ręcznie później w Autoryzacjach.
      }
    }

    return 'Wyjazd na STP: ${selected.map((c) => c.name.isEmpty ? c.evidenceNumber : c.name).join(', ')}';
  }

  /// Osobne, samodzielne narzędzie (Przerwy Metro M1) wdrożone jako własna
  /// strona — na razie nie ma wspólnego logowania ani danych z tą aplikacją
  /// (patrz `metro-relief-planner-main`), więc otwieramy je zwyczajnie w
  /// przeglądarce zamiast integrować na siłę.
  Future<void> _openReliefPlanner() => _launchOrNotify(
        Uri.parse('https://przerwy-metro.web.app'),
        'Nie udało się otworzyć narzędzia Przerwy',
        mode: LaunchMode.externalApplication,
      );

  /// Jedna obsługa porażki dla telefonu/SMS-a/przeglądarki: zamiast cichego
  /// „nic się nie stało" użytkownik widzi snackbar (patrz launchExternal —
  /// dlaczego nie ma tu canLaunchUrl).
  Future<void> _launchOrNotify(
    Uri uri,
    String failureMessage, {
    LaunchMode mode = LaunchMode.platformDefault,
  }) async {
    final ok = await launchExternal(uri, mode: mode);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(failureMessage)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final shiftProvider = context.watch<ShiftProvider>();
    final restrictionProvider = context.watch<LineSpeedRestrictionProvider>();
    final closureProvider = context.watch<LineClosureProvider>();
    final appUser = auth.appUser;
    // Ekran pyta wyłącznie o UPRAWNIENIA (patrz capability.dart), nigdy o
    // stanowisko: dyspozytor czy warsztatowiec nie prowadzi pociągu, więc nie
    // dostaje kafelków jazdy, a to, co zostaje (sytuacja ruchowa, zamknięcia
    // i ograniczenia, płachty i grafiki do wglądu, spis telefonów, książki
    // pokładowe…), jest dla niego kompletnym ekranem głównym.
    final canDrive = appUser?.can(Capability.drive) ?? false;
    final canSeeReports = appUser?.can(Capability.reviewReports) ?? false;
    final canManageAuthorizations =
        appUser?.can(Capability.manageAuthorizations) ?? false;
    final canUseBreakPlanner =
        appUser?.can(Capability.useBreakPlanner) ?? false;
    final isAdmin = appUser?.isAdmin ?? false;
    final canIssueSpecialOrders =
        appUser?.can(Capability.issueSpecialOrders) ?? false;
    // Dostawca rozkazów bywa nieobecny w testach tego ekranu — stąd „?".
    final specialOrders = context.watch<SpecialOrderProvider?>();
    final pendingSpecialOrders = specialOrders?.pending.length ?? 0;
    // Rozkaz jest adresowany do osoby: konto bez uprawnienia jazdy, które
    // mimo to rozkaz dostało, też musi mieć do niego kafelek.
    final showMySpecialOrders =
        canDrive || (specialOrders?.orders.isNotEmpty ?? false);
    final activeShift = shiftProvider.activeShift;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Maszynistownik'),
                if (_expiringSoon.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const MyAuthorizationsScreen(),
                      ),
                    ),
                    child: Icon(
                      Icons.warning_amber_rounded,
                      size: 16,
                      color: _expiringSoon.any((a) => a.isExpired)
                          ? Colors.red
                          : Colors.orange,
                    ),
                  ),
                ],
              ],
            ),
            Text(
              _headerDateTimeLabel,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.normal,
              ),
            ),
          ],
        ),
        actions: [
          if (activeShift != null)
            _buildShiftBadge(context, activeShift, shiftProvider),
          if (appUser != null)
            GestureDetector(
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ProfileScreen()),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    appUser.displayName,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    // Stanowisko to to, kim ktoś jest w zakładzie;
                    // administrowanie aplikacją jest osobną, techniczną
                    // flagą, więc dopisujemy ją obok, zamiast nią
                    // zastępować stanowisko (konto z dawną rolą
                    // „administrator" nie widziałoby inaczej, że nią jest).
                    appUser.isAdmin
                        ? '${appUser.position.label} · administrator'
                        : appUser.position.label,
                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                ],
              ),
            ),
          const SizedBox(width: 8),
          IconButton(
            icon: const Icon(Icons.person),
            tooltip: 'Mój profil',
            onPressed: appUser == null
                ? null
                : () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const ProfileScreen()),
                  ),
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Wyloguj',
            onPressed: () => auth.signOut(),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_handover != null && appUser != null)
            _buildHandoverBanner(context, appUser),
          // Służbę rozpoczyna tylko ten, kto może prowadzić pociąg; trwającą
          // (kostka w górnym pasku) da się zakończyć zawsze — także po
          // zmianie stanowiska w trakcie służby.
          if (canDrive) _buildShiftBanner(context, activeShift, shiftProvider),
          if (closureProvider.activeClosures.isNotEmpty)
            _buildActiveClosuresBanner(context, closureProvider.activeClosures),
          if (restrictionProvider.activeRestrictions.isNotEmpty)
            _buildActiveRestrictionsBanner(
              context,
              restrictionProvider.activeRestrictions,
            ),
          Expanded(
            child: GridView(
              padding: const EdgeInsets.all(16),
              // Zamiast sztywnych 2 kolumn (myślanych pod telefon) — tyle
              // kolumn, ile zmieści się przy kafelkach ok. 220px szerokości,
              // więc na dużym ekranie web jest ich dużo obok siebie, a na
              // telefonie wciąż wygodne 2.
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 220,
                mainAxisSpacing: 16,
                crossAxisSpacing: 16,
                childAspectRatio: 1.1,
              ),
              children: [
                // Dla wydającego (dyspozytor) to główne narzędzie — pierwszy
                // kafelek; ma własny przycisk „Wydaj rozkaz".
                if (canIssueSpecialOrders)
                  _HomeTile(
                    icon: Icons.fact_check,
                    label: 'Wydawanie rozkazów',
                    color: Colors.lightBlueAccent,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const SpecialOrdersBoardScreen(),
                      ),
                    ),
                  ),
                if (canDrive)
                  _HomeTile(
                    icon: Icons.access_time_filled,
                    label: 'Zegar punktualności',
                    color: Colors.blueAccent,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const PunctualityClockScreen(),
                      ),
                    ),
                  ),
                if (showMySpecialOrders)
                  _HomeTile(
                    icon: pendingSpecialOrders > 0
                        ? Icons.assignment_late
                        : Icons.assignment,
                    label: 'Rozkazy szczególne',
                    color: Colors.amber,
                    // Ile rozkazów czeka na potwierdzenie — liczba, nie sama
                    // kropka w kolorze.
                    badge: pendingSpecialOrders,
                    badgeSemantics: 'czeka na potwierdzenie',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const MySpecialOrdersScreen(),
                      ),
                    ),
                  ),
                _HomeTile(
                  icon: Icons.map,
                  label: 'Rozkłady i trasy',
                  color: Colors.teal,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SchedulesScreen()),
                  ),
                ),
                _HomeTile(
                  icon: Icons.route,
                  label: 'Sytuacja ruchowa',
                  color: Colors.deepPurpleAccent,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const TrafficSituationScreen(),
                    ),
                  ),
                ),
                _HomeTile(
                  icon: Icons.report_problem,
                  label: 'Zgłoś usterkę',
                  color: Colors.orangeAccent,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const IncidentFormScreen(),
                    ),
                  ),
                ),
                _HomeTile(
                  icon: Icons.speed,
                  label: 'Ograniczenia na linii',
                  color: Colors.amber,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const LineSpeedRestrictionsScreen(),
                    ),
                  ),
                ),
                _HomeTile(
                  icon: Icons.block,
                  label: 'Zamknięcia odcinków',
                  color: Colors.red,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const LineClosuresScreen(),
                    ),
                  ),
                ),
                _HomeTile(
                  icon: Icons.polyline,
                  label: 'Geometria linii',
                  color: Colors.blueGrey,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const MetroGeometryMapScreen(),
                    ),
                  ),
                ),
                if (appUser != null)
                  _HomeTile(
                    icon: Icons.menu_book,
                    label: 'Książki pokładowe',
                    color: Colors.deepOrange,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const RollingStockLogbooksScreen(),
                      ),
                    ),
                  ),
                if (canDrive)
                  _HomeTile(
                    icon: Icons.checklist,
                    label: 'Checklisty',
                    color: Colors.purpleAccent,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const ChecklistScreen(),
                      ),
                    ),
                  ),
                _HomeTile(
                  icon: Icons.contact_phone,
                  label: 'Spis telefonów',
                  color: Colors.lightGreen,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const DirectoryScreen()),
                  ),
                ),
                _HomeTile(
                  icon: Icons.event_note,
                  label: 'Grafiki',
                  color: Colors.indigoAccent,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const RosterScreen()),
                  ),
                ),
                // Historia WŁASNYCH służb — bez uprawnienia do jazdy nie ma
                // jak żadnej rozpocząć, więc lista byłaby zawsze pusta.
                if (canDrive)
                  _HomeTile(
                    icon: Icons.history_edu,
                    label: 'Moje zmiany',
                    color: Colors.cyan,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const MyShiftsScreen()),
                    ),
                  ),
                // Materiały do nauki są statyczne i lokalne (bundlowane w
                // appce, bez zależności od Firestore) — dostępne też bez
                // konta i dla każdego stanowiska, tak jak Spis telefonów.
                _HomeTile(
                  icon: Icons.quiz,
                  label: 'Egzamin okresowy',
                  color: Colors.green,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const ExamSetupScreen()),
                  ),
                ),
                if (canSeeReports)
                  _HomeTile(
                    icon: Icons.assignment_ind,
                    label: 'Zgłoszenia maszynistów',
                    color: Colors.redAccent,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const InstructorReportsScreen(),
                      ),
                    ),
                  ),
                // Płachty ogląda każdy zatwierdzony użytkownik — edycja i
                // tak jest ograniczona uprawnieniem wewnątrz DutyRosterScreen.
                if (appUser != null)
                  _HomeTile(
                    icon: Icons.groups,
                    label: 'Płachty',
                    color: Colors.pink,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const DutyRosterScreen(),
                      ),
                    ),
                  ),
                if (canManageAuthorizations)
                  _HomeTile(
                    icon: Icons.verified_user,
                    label: 'Autoryzacje',
                    color: Colors.lightBlueAccent,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const AuthorizationsScreen(),
                      ),
                    ),
                  ),
                // Podgląd WŁASNYCH autoryzacji — dla każdego, kto prowadzi
                // pociągi (zarządzający mają dodatkowo kafelek "Autoryzacje"
                // do wszystkich). Autoryzacje dotyczą wyłącznie jazdy (linie,
                // stacje, serie taboru), więc stanowiska bez niej nie mają
                // tu czego oglądać.
                if (canDrive)
                  _HomeTile(
                    icon: Icons.badge,
                    label: 'Moje autoryzacje',
                    color: Colors.lightBlue,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const MyAuthorizationsScreen(),
                      ),
                    ),
                  ),
                if (isAdmin)
                  _HomeTile(
                    icon: Icons.free_breakfast,
                    label: 'Przerwy',
                    color: Colors.brown,
                    onTap: _openReliefPlanner,
                  ),
                if (canUseBreakPlanner)
                  _HomeTile(
                    icon: Icons.auto_awesome,
                    label: 'Generator przerw',
                    color: Colors.brown.shade300,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const ReliefBreakPlannerScreen(),
                      ),
                    ),
                  ),
                if (isAdmin)
                  _HomeTile(
                    icon: Icons.admin_panel_settings,
                    label: 'Panel administratora',
                    color: Colors.amber,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const AdminPanelScreen(),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const IncidentListScreen()),
        ),
        icon: const Icon(Icons.list_alt),
        label: const Text('Historia zgłoszeń'),
      ),
    );
  }

  Widget _buildHandoverBanner(BuildContext context, AppUser appUser) {
    final info = _handover!;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.indigo.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.indigo),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Drużyna ${info.teamId} · ${info.lineName} · Zmiana ${_romanShift(info.myShift)} · '
            '${_obiegTrainLabel(info.obiegAndTrain)}',
            style: const TextStyle(fontSize: 11, color: Colors.grey),
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _handoverPersonTile(
                  label: 'Zmieniam',
                  name: info.predecessorName,
                  evidenceNumber: info.predecessorEvidenceNumber,
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4),
                child: Icon(Icons.arrow_forward, size: 14, color: Colors.grey),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Ja',
                      style: TextStyle(fontSize: 10, color: Colors.grey),
                    ),
                    Text(
                      appUser.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4),
                child: Icon(Icons.arrow_forward, size: 14, color: Colors.grey),
              ),
              Expanded(
                child: _handoverPersonTile(
                  label: 'Zmieni mnie',
                  name: info.successorName,
                  evidenceNumber: info.successorEvidenceNumber,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _handoverPersonTile({
    required String label,
    String? name,
    String? evidenceNumber,
  }) {
    final hasPerson = name != null && name.isNotEmpty;
    return InkWell(
      onTap: hasPerson
          ? () => _showContactActions(name, evidenceNumber ?? '')
          : null,
      borderRadius: BorderRadius.circular(6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 10, color: Colors.grey)),
          Text(
            hasPerson ? name : '—',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: hasPerson ? Colors.indigoAccent : Colors.grey,
            ),
          ),
        ],
      ),
    );
  }

  /// Tylko stan "nie na służbie" — kiedy służba jest aktywna, jej status
  /// pokazuje się jako mała kostka w górnym pasku (patrz _buildShiftBadge),
  /// nie tu w treści ekranu.
  Widget _buildShiftBanner(
    BuildContext context,
    Shift? activeShift,
    ShiftProvider shiftProvider,
  ) {
    if (activeShift != null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const StartShiftScreen()),
          ),
          icon: const Icon(Icons.play_circle_fill),
          label: const Text('Rozpocznij służbę'),
        ),
      ),
    );
  }

  /// Mała kostka w górnym pasku (między ostrzeżeniem o autoryzacji a
  /// imieniem/nazwiskiem) zastępująca dawny pełnej szerokości baner "Na
  /// służbie" — dotknięcie rozwija szczegóły służby w arkuszu na dole
  /// ekranu, skąd można też zakończyć służbę.
  Widget _buildShiftBadge(
    BuildContext context,
    Shift activeShift,
    ShiftProvider shiftProvider,
  ) {
    return GestureDetector(
      onTap: () => _showShiftDetailsSheet(context, activeShift, shiftProvider),
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 4),
        child: Icon(Icons.play_circle, size: 18, color: Colors.green),
      ),
    );
  }

  void _showShiftDetailsSheet(
    BuildContext context,
    Shift activeShift,
    ShiftProvider shiftProvider,
  ) {
    final details = [
      'Linia ${activeShift.lineName}',
      if (activeShift.obiegNumber != null) 'Obieg ${activeShift.obiegNumber}',
      if (shiftProvider.currentTrainNumber != null)
        'Pociąg ${shiftProvider.currentTrainNumber}',
    ].join(' · ');

    showModalBottomSheet(
      context: context,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.play_circle, color: Colors.green),
                SizedBox(width: 8),
                Text(
                  'Na służbie',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: Colors.green,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(details),
            const SizedBox(height: 4),
            Text(
              'Od ${DateFormat('HH:mm').format(activeShift.startedAt)}',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () {
                  Navigator.pop(sheetContext);
                  _endShift(shiftProvider);
                },
                child: const Text('Zakończ służbę'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActiveClosuresBanner(
    BuildContext context,
    List<LineClosure> closures,
  ) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.red.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.red),
      ),
      child: InkWell(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const LineClosuresScreen()),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.block, color: Colors.red),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Zamknięty odcinek — rozjazd ruchu',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.red,
                    ),
                  ),
                  for (final c in closures)
                    Text(
                      '${c.fromStationCode}–${c.toStationCode}'
                      '${c.reason.isNotEmpty ? ' · ${c.reason}' : ''}',
                      style: const TextStyle(fontSize: 12),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActiveRestrictionsBanner(
    BuildContext context,
    List<LineSpeedRestriction> restrictions,
  ) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.amber),
      ),
      child: InkWell(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => const LineSpeedRestrictionsScreen(),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.speed, color: Colors.amber),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Ograniczenia prędkości',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.amber,
                    ),
                  ),
                  for (final r in restrictions)
                    Text(
                      'Szlak ${r.segmentCode} ${r.trackLabel} · ${r.speedKmh} km/h',
                      style: const TextStyle(fontSize: 12),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HandoverInfo {
  final String teamId;
  final String lineName;
  final int myShift;
  final String obiegAndTrain;
  final String? predecessorName;
  final String? predecessorEvidenceNumber;
  final String? successorName;
  final String? successorEvidenceNumber;

  _HandoverInfo({
    required this.teamId,
    required this.lineName,
    required this.myShift,
    this.obiegAndTrain = '',
    this.predecessorName,
    this.predecessorEvidenceNumber,
    this.successorName,
    this.successorEvidenceNumber,
  });
}

class _HomeTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  /// Licznik w rogu kafelka (np. rozkazy czekające na potwierdzenie);
  /// 0 — bez licznika.
  final int badge;

  /// Co liczy [badge] — dla czytników ekranu („2 czeka na potwierdzenie").
  final String badgeSemantics;

  const _HomeTile({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.badge = 0,
    this.badgeSemantics = '',
  });

  @override
  Widget build(BuildContext context) {
    final card = Card(
      color: color.withValues(alpha: 0.15),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: color.withValues(alpha: 0.4)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 48, color: color),
            const SizedBox(height: 12),
            Text(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
    if (badge <= 0) return card;
    return Stack(
      fit: StackFit.expand,
      children: [
        card,
        Positioned(
          top: 10,
          right: 10,
          // Licznik nie przechwytuje dotknięć — cały kafelek zostaje celem.
          child: IgnorePointer(
            child: Semantics(
              label: '$badge $badgeSemantics'.trim(),
              child: ExcludeSemantics(
                child: Container(
                  constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.red.shade700,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: Colors.white, width: 1.5),
                  ),
                  child: Text(
                    '$badge',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
