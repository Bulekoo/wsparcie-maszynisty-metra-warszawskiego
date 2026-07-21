import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/machinist_authorization.dart';
import '../models/shift.dart';
import '../models/user_role.dart';
import '../providers/auth_provider.dart';
import '../providers/checklist_provider.dart';
import '../providers/shift_provider.dart';
import '../services/admin_service.dart';
import '../services/app_settings_service.dart';
import '../services/auth_service.dart';
import '../services/notification_service.dart';
import '../widgets/stp_trip_picker.dart';
import 'admin_panel_screen.dart';
import 'authorizations_screen.dart';
import 'checklist_screen.dart';
import 'directory_screen.dart';
import 'duty_roster_screen.dart';
import 'incident_form_screen.dart';
import 'incident_list_screen.dart';
import 'instructor_reports_screen.dart';
import 'my_authorizations_screen.dart';
import 'my_shifts_screen.dart';
import 'profile_screen.dart';
import 'punctuality_clock_screen.dart';
import 'relief_planner_screen.dart';
import 'relief_planner_screen_v2.dart';
import 'roster_screen.dart';
import 'schedules_screen.dart';
import 'shift_checklist_gate_screen.dart';
import 'shift_report_screen.dart';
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final auth = context.read<AuthProvider>();
      final appUser = auth.appUser;
      if (appUser != null) {
        context.read<ShiftProvider>().loadActiveShift(appUser.uid);
        _loadExpiringAuthorizations(appUser);
      }
    });
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  /// Sprawdza WŁASNE autoryzacje względem progu ostrzeżenia ustawionego przez
  /// administratora (patrz AppSettingsService) — jeśli któraś kończy się w
  /// tym okresie (albo już wygasła), pokazuje baner na górze ekranu i próbuje
  /// pokazać powiadomienie przeglądarki (patrz notification_service.dart —
  /// to nie jest prawdziwy push w tle, tylko przy otwarciu apki).
  Future<void> _loadExpiringAuthorizations(AppUser appUser) async {
    try {
      final days = await AppSettingsService().getAuthorizationWarningDays();
      if (!mounted) return;
      final now = DateTime.now();
      final expiring = appUser.authorizations
          .where((a) => a.expiresAt.difference(now).inDays <= days)
          .toList()
        ..sort((a, b) => a.expiresAt.compareTo(b.expiresAt));
      if (!mounted) return;
      setState(() => _expiringSoon = expiring);
      if (expiring.isEmpty) return;

      final dateFormat = DateFormat('dd.MM.yyyy');
      final body = expiring
          .map((a) => a.isExpired
              ? '${a.type.label}: wygasła ${dateFormat.format(a.expiresAt)}'
              : '${a.type.label}: do ${dateFormat.format(a.expiresAt)}')
          .join(', ');
      await AuthorizationNotificationService().showExpiryWarning(
        title: 'Kończąca się autoryzacja',
        body: body,
      );
    } catch (_) {
      // Brak sieci/dostępu — baner po prostu się nie pokaże.
    }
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
    final checklistResult = await Navigator.push<Map<String, int>>(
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

    final appUser = context.read<AuthProvider>().appUser;
    final isInstructorOrAdmin =
        appUser?.role == UserRole.instruktor || appUser?.role == UserRole.administrator;
    String? instructorNotes;
    if (isInstructorOrAdmin && activeLineName != null) {
      if (!mounted) return;
      instructorNotes = await _recordStpTrips(lineName: activeLineName);
    }
    if (!mounted) return;

    final ended = await shiftProvider.endShift(
      postChecklistDone: checklistResult['done'],
      postChecklistTotal: checklistResult['total'],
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
        SnackBar(content: Text(shiftProvider.errorMessage ?? 'Nie udało się zakończyć zmiany')),
      );
    }
  }

  /// Tylko dla instruktora/administratora, przy zakończeniu WŁASNEJ służby —
  /// wybór osób z dzisiejszej płachty (drużyny + stacje manewrowe) danej
  /// linii, które wyjeżdżały na STP. W przeciwieństwie do wolnego tekstu
  /// każdy wybór jest od razu powiązany z realnym numerem ewidencyjnym, więc
  /// od razu odświeżamy tej osobie autoryzację STP (jeśli ma konto w
  /// aplikacji) — nie tylko dopisujemy notatkę do raportu.
  Future<String?> _recordStpTrips({required String lineName}) async {
    final dateKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final selected = await showStpTripPicker(context, lineName: lineName, date: dateKey);
    if (selected == null || selected.isEmpty) return null;
    if (!mounted) return null;

    final linked = selected.where((c) => c.evidenceNumber.isNotEmpty).toList();
    if (linked.isNotEmpty) {
      try {
        final adminService = AdminService();
        final currentUid = context.read<AuthProvider>().appUser?.uid ?? '';
        final users = await adminService.listUsers();
        final byServiceNumber = {for (final u in users) if (u.serviceNumber.isNotEmpty) u.serviceNumber: u};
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
  Future<void> _openReliefPlanner() async {
    final uri = Uri.parse('https://przerwy-metro.web.app');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nie udało się otworzyć narzędzia Przerwy')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final shiftProvider = context.watch<ShiftProvider>();
    final appUser = auth.appUser;
    final canSeeReports = appUser != null &&
        (appUser.role == UserRole.instruktor || appUser.role == UserRole.administrator);
    final isAdmin = appUser?.role == UserRole.administrator;
    final activeShift = shiftProvider.activeShift;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Maszynistownik'),
            Text(
              _headerDateTimeLabel,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.normal),
            ),
          ],
        ),
        actions: [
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
                  Text(appUser.displayName, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  Text(
                    appUser.role.label,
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
          if (_expiringSoon.isNotEmpty) _buildAuthorizationBanner(context),
          _buildShiftBanner(context, activeShift, shiftProvider),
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
                _HomeTile(
                  icon: Icons.access_time_filled,
                  label: 'Zegar punktualności',
                  color: Colors.blueAccent,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const PunctualityClockScreen()),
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
                    MaterialPageRoute(builder: (_) => const TrafficSituationScreen()),
                  ),
                ),
                _HomeTile(
                  icon: Icons.report_problem,
                  label: 'Zgłoś usterkę',
                  color: Colors.orangeAccent,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const IncidentFormScreen()),
                  ),
                ),
                _HomeTile(
                  icon: Icons.checklist,
                  label: 'Checklisty',
                  color: Colors.purpleAccent,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const ChecklistScreen()),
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
                _HomeTile(
                  icon: Icons.history_edu,
                  label: 'Moje zmiany',
                  color: Colors.cyan,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const MyShiftsScreen()),
                  ),
                ),
                if (canSeeReports)
                  _HomeTile(
                    icon: Icons.assignment_ind,
                    label: 'Zgłoszenia maszynistów',
                    color: Colors.redAccent,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const InstructorReportsScreen()),
                    ),
                  ),
                // Płachty ogląda każdy zatwierdzony użytkownik (maszynista
                // wzwyż) — edycja i tak jest ograniczona do instruktora i
                // administratora wewnątrz DutyRosterScreen.
                if (appUser != null)
                  _HomeTile(
                    icon: Icons.groups,
                    label: 'Płachty',
                    color: Colors.pink,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const DutyRosterScreen()),
                    ),
                  ),
                if (canSeeReports)
                  _HomeTile(
                    icon: Icons.verified_user,
                    label: 'Autoryzacje',
                    color: Colors.lightBlueAccent,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const AuthorizationsScreen()),
                    ),
                  ),
                // Podgląd WŁASNYCH autoryzacji — dla każdego zatwierdzonego
                // konta, nie tylko instruktora/administratora (ci mają
                // dodatkowo kafelek "Autoryzacje" do zarządzania wszystkimi).
                if (appUser != null)
                  _HomeTile(
                    icon: Icons.badge,
                    label: 'Moje autoryzacje',
                    color: Colors.lightBlue,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const MyAuthorizationsScreen()),
                    ),
                  ),
                if (isAdmin)
                  _HomeTile(
                    icon: Icons.free_breakfast,
                    label: 'Przerwy',
                    color: Colors.brown,
                    onTap: _openReliefPlanner,
                  ),
                if (isAdmin)
                  _HomeTile(
                    icon: Icons.science,
                    label: 'Przerwy (beta)',
                    color: Colors.brown.shade200,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const ReliefPlannerScreen()),
                    ),
                  ),
                if (isAdmin)
                  _HomeTile(
                    icon: Icons.workspace_premium,
                    label: 'Przerwy (beta 2)',
                    color: Colors.brown.shade400,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const ReliefPlannerScreenV2()),
                    ),
                  ),
                if (isAdmin)
                  _HomeTile(
                    icon: Icons.admin_panel_settings,
                    label: 'Panel administratora',
                    color: Colors.amber,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const AdminPanelScreen()),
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

  Widget _buildAuthorizationBanner(BuildContext context) {
    final dateFormat = DateFormat('dd.MM.yyyy');
    final hasExpired = _expiringSoon.any((a) => a.isExpired);
    final color = hasExpired ? Colors.red : Colors.orange;
    final text = _expiringSoon
        .map((a) => a.isExpired
            ? '${a.type.label} (wygasła ${dateFormat.format(a.expiresAt)})'
            : '${a.type.label} (do ${dateFormat.format(a.expiresAt)})')
        .join(' · ');

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Material(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const MyAuthorizationsScreen()),
          ),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: color),
            ),
            child: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        hasExpired ? 'Wygasła autoryzacja' : 'Kończąca się autoryzacja',
                        style: TextStyle(fontWeight: FontWeight.bold, color: color),
                      ),
                      Text(text, style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: color),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildShiftBanner(BuildContext context, Shift? activeShift, ShiftProvider shiftProvider) {
    if (activeShift == null) {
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

    final details = [
      'Linia ${activeShift.lineName}',
      if (activeShift.obiegNumber != null) 'Obieg ${activeShift.obiegNumber}',
      if (activeShift.trainNumber != null) 'Pociąg ${activeShift.trainNumber}',
    ].join(' · ');

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.green.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.green),
      ),
      child: Row(
        children: [
          const Icon(Icons.play_circle, color: Colors.green),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Na służbie',
                    style: TextStyle(fontWeight: FontWeight.bold, color: Colors.green)),
                Text(details, style: const TextStyle(fontSize: 12)),
                Text(
                  'Od ${DateFormat('HH:mm').format(activeShift.startedAt)}',
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () => _endShift(shiftProvider),
            child: const Text('Zakończ zmianę'),
          ),
        ],
      ),
    );
  }
}

class _HomeTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _HomeTile({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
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
  }
}
