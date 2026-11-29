import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/capability.dart';
import '../models/line_speed_restriction.dart';
import '../providers/auth_provider.dart';
import '../providers/shift_provider.dart';
import '../providers/special_order_provider.dart';
import '../services/line_speed_restriction_sync_service.dart';
import '../widgets/special_orders_hub.dart';

/// „Ograniczenia na linii": ograniczenia prędkości oraz rozkazy szczególne.
///
/// Zakładka ograniczeń — przegląd i potwierdzanie ograniczeń prędkości,
/// widoczna dla każdego (żeby zgłaszający widział status własnego
/// zgłoszenia), ale akcje potwierdzania/odrzucania/kończenia tylko z
/// uprawnieniem "zarządzanie ruchem" ([Capability.manageTraffic], patrz
/// firestore.rules). Zakładka rozkazów — wejście do własnych rozkazów
/// szczególnych i do tablicy wydającego (patrz [SpecialOrdersHub]).
class LineSpeedRestrictionsScreen extends StatefulWidget {
  /// Zakładka otwarta na starcie: 0 — ograniczenia, 1 — rozkazy szczególne.
  final int initialTab;

  const LineSpeedRestrictionsScreen({super.key, this.initialTab = 0});

  @override
  State<LineSpeedRestrictionsScreen> createState() =>
      _LineSpeedRestrictionsScreenState();
}

class _LineSpeedRestrictionsScreenState
    extends State<LineSpeedRestrictionsScreen> {
  final _sync = LineSpeedRestrictionSyncService();
  static const _lines = ['M1', 'M2'];
  late String _selectedLine;

  @override
  void initState() {
    super.initState();
    final activeLine = context.read<ShiftProvider>().activeShift?.lineName;
    _selectedLine = activeLine != null && _lines.contains(activeLine)
        ? activeLine
        : _lines.first;
  }

  // To samo uprawnienie, którym reguły Firestore bronią update — inaczej
  // przycisk byłby widoczny, a zapis odrzucany (albo odwrotnie).
  bool get _canModerate =>
      context.read<AuthProvider>().appUser?.can(Capability.manageTraffic) ??
      false;

  @override
  Widget build(BuildContext context) {
    final appUser = context.watch<AuthProvider>().appUser;
    // Dostawca bywa nieobecny w testach tego ekranu — stąd typ z „?".
    final orders = context.watch<SpecialOrderProvider?>();
    final pendingOrders = orders?.pending.length ?? 0;
    return DefaultTabController(
      length: 2,
      initialIndex: widget.initialTab.clamp(0, 1),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Ograniczenia na linii'),
          bottom: TabBar(
            tabs: [
              const Tab(text: 'Ograniczenia prędkości'),
              // Liczba słowem w nazwie zakładki — nie sama kropka w kolorze.
              Tab(
                text: pendingOrders > 0
                    ? 'Rozkazy szczególne ($pendingOrders)'
                    : 'Rozkazy szczególne',
              ),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _restrictionsTab(),
            SpecialOrdersHub(
              canIssue: appUser?.can(Capability.issueSpecialOrders) ?? false,
              canDrive: appUser?.can(Capability.drive) ?? false,
              orders: orders,
            ),
          ],
        ),
      ),
    );
  }

  Widget _restrictionsTab() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Wrap(
            spacing: 8,
            children: _lines
                .map(
                  (l) => ChoiceChip(
                    label: Text(l),
                    selected: _selectedLine == l,
                    onSelected: (_) => setState(() => _selectedLine = l),
                  ),
                )
                .toList(),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: StreamBuilder<List<LineSpeedRestriction>>(
            stream: _sync.watchAllForLine(_selectedLine),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              // Po błędzie strumienia (konto jeszcze niezatwierdzone →
              // permission-denied, brak indeksu) snapshot.data jest null —
              // bez tej gałęzi ekran ogłaszał "Brak zgłoszonych ograniczeń",
              // choć na linii mogą obowiązywać aktywne ograniczenia. Fałszywe
              // "brak" jest tu gorsze niż brak wyniku (jak w zamknięciach).
              if (snapshot.hasError) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      'Błąd wczytywania ograniczeń: ${snapshot.error}',
                      style: const TextStyle(color: Colors.red),
                      textAlign: TextAlign.center,
                    ),
                  ),
                );
              }
              final restrictions = snapshot.data ?? [];
              if (restrictions.isEmpty) {
                return const Center(child: Text('Brak zgłoszonych ograniczeń'));
              }
              return ListView.builder(
                itemCount: restrictions.length,
                itemBuilder: (context, index) => _RestrictionTile(
                  restriction: restrictions[index],
                  canModerate: _canModerate,
                  sync: _sync,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _RestrictionTile extends StatelessWidget {
  final LineSpeedRestriction restriction;
  final bool canModerate;
  final LineSpeedRestrictionSyncService sync;

  const _RestrictionTile({
    required this.restriction,
    required this.canModerate,
    required this.sync,
  });

  Color get _statusColor {
    switch (restriction.status) {
      case RestrictionStatus.pending:
        return Colors.orange;
      case RestrictionStatus.confirmed:
        return Colors.green;
      case RestrictionStatus.rejected:
        return Colors.red;
      case RestrictionStatus.cleared:
        return Colors.grey;
    }
  }

  String get _statusLabel {
    switch (restriction.status) {
      case RestrictionStatus.pending:
        return 'Oczekuje na potwierdzenie';
      case RestrictionStatus.confirmed:
        return 'Aktywne';
      case RestrictionStatus.rejected:
        return 'Odrzucone';
      case RestrictionStatus.cleared:
        return 'Zakończone';
    }
  }

  Future<void> _confirm(BuildContext context) async {
    final appUser = context.read<AuthProvider>().appUser;
    await sync.confirm(
      restriction.id,
      confirmedByUid: appUser?.uid ?? '',
      confirmedByName: appUser?.displayName ?? '',
    );
  }

  Future<void> _reject() => sync.reject(restriction.id);

  Future<void> _clear(BuildContext context) async {
    final appUser = context.read<AuthProvider>().appUser;
    await sync.clear(
      restriction.id,
      clearedByUid: appUser?.uid ?? '',
      clearedByName: appUser?.displayName ?? '',
    );
  }

  @override
  Widget build(BuildContext context) {
    final dateFormat = DateFormat('dd.MM HH:mm');
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.speed, color: _statusColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Szlak ${restriction.segmentCode} ${restriction.trackLabel} · ${restriction.speedKmh} km/h',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                Text(
                  _statusLabel,
                  style: TextStyle(
                    color: _statusColor,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Zgłosił: ${restriction.reportedByName} · ${dateFormat.format(restriction.createdAt)}',
            ),
            if (restriction.reason.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(restriction.reason),
            ],
            if (canModerate &&
                restriction.status == RestrictionStatus.pending) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton(
                    onPressed: () => _confirm(context),
                    child: const Text('Potwierdź'),
                  ),
                  OutlinedButton(
                    onPressed: _reject,
                    child: const Text('Odrzuć'),
                  ),
                ],
              ),
            ],
            if (canModerate &&
                restriction.status == RestrictionStatus.confirmed) ...[
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => _clear(context),
                child: const Text('Zakończ'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
