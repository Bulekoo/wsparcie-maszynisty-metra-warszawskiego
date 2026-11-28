import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/fleet_repository.dart';
import '../models/capability.dart';
import '../models/fleet_train.dart';
import '../providers/auth_provider.dart';
import '../providers/shift_provider.dart';
import '../services/incident_sync_service.dart';
import 'train_logbook_screen.dart';

class _LogbooksOverview {
  final List<FleetTrain> trains;
  final Map<String, int> openCountByTrain;
  _LogbooksOverview({required this.trains, required this.openCountByTrain});
}

/// Z uprawnieniem [Capability.manageRollingStock] (m.in. warsztat,
/// dyspozytor elektrowozowni, kierownictwo) widać książki pokładowe
/// wszystkich składów; pozostali widzą tylko książkę składu, na którym
/// akurat mają służbę (patrz żądanie użytkownika).
class RollingStockLogbooksScreen extends StatefulWidget {
  const RollingStockLogbooksScreen({super.key});

  @override
  State<RollingStockLogbooksScreen> createState() =>
      _RollingStockLogbooksScreenState();
}

class _RollingStockLogbooksScreenState
    extends State<RollingStockLogbooksScreen> {
  late Future<_LogbooksOverview> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<_LogbooksOverview> _load() async {
    final trains = await FleetRepository().getAllTrains();
    final faults = await IncidentSyncService().fetchAllRollingStockFaults();
    final openByTrain = <String, int>{};
    for (final trainNumber in trains.map((t) => t.number)) {
      final entries = faults
          .where((f) => f.trainNumber == trainNumber)
          .toList();
      final resolvedIds = entries
          .where((e) => e.isResolution)
          .map((e) => e.resolvesIncidentId)
          .whereType<String>()
          .toSet();
      final openCount = entries
          .where((e) => !e.isResolution && !resolvedIds.contains(e.firestoreId))
          .length;
      openByTrain[trainNumber] = openCount;
    }
    return _LogbooksOverview(trains: trains, openCountByTrain: openByTrain);
  }

  @override
  Widget build(BuildContext context) {
    final appUser = context.watch<AuthProvider>().appUser;
    final seesAllTrains =
        appUser?.can(Capability.manageRollingStock) ?? false;

    if (!seesAllTrains) {
      return const _MyTrainLogbook();
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Książki pokładowe')),
      body: FutureBuilder<_LogbooksOverview>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return const Center(
              child: Text('Nie udało się wczytać zestawienia taboru'),
            );
          }
          final overview = snapshot.data!;
          return ListView.builder(
            itemCount: overview.trains.length,
            itemBuilder: (context, index) {
              final train = overview.trains[index];
              final openCount = overview.openCountByTrain[train.number] ?? 0;
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: openCount > 0
                      ? Colors.red.withValues(alpha: 0.2)
                      : Colors.green.withValues(alpha: 0.15),
                  child: Icon(
                    openCount > 0 ? Icons.error_outline : Icons.check,
                    color: openCount > 0 ? Colors.red : Colors.green,
                    size: 20,
                  ),
                ),
                title: Text('Skład ${train.number}'),
                subtitle: Text(
                  FleetModelGroup.knownLabels[train.modelGroup] ??
                      train.modelGroup,
                ),
                trailing: openCount > 0
                    ? Chip(
                        label: Text('$openCount otwarte'),
                        backgroundColor: Colors.red.withValues(alpha: 0.15),
                        labelStyle: const TextStyle(
                          fontSize: 11,
                          color: Colors.red,
                        ),
                      )
                    : null,
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => TrainLogbookScreen(
                      trainNumber: train.number,
                      modelGroup: train.modelGroup,
                      cars: train.cars,
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// Słucha WYŁĄCZNIE numeru pociągu (context.select), nie całego
/// ShiftProvidera: każdy jego notifyListeners (np. kolejny snapshot płachty
/// z serwera, poprawka instruktora na płachcie) przebudowywał ten widget z
/// nowym Future, FutureBuilder wracał do kręciołka i niszczył State
/// TrainLogbookScreen — razem z otwartym dialogiem wpisu usterki, którego
/// zapis ginął bez komunikatu. Numer trafia do [_MyTrainLogbookLoader] z
/// kluczem, więc Future powstaje raz na numer pociągu.
class _MyTrainLogbook extends StatelessWidget {
  const _MyTrainLogbook();

  @override
  Widget build(BuildContext context) {
    final trainNumber = context.select((ShiftProvider p) => p.currentTrainNumber);

    if (trainNumber == null || trainNumber.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Książka pokładowa')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Rozpocznij służbę, żeby zobaczyć książkę pokładową swojego składu.',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    return _MyTrainLogbookLoader(key: ValueKey(trainNumber), trainNumber: trainNumber);
  }
}

class _MyTrainLogbookLoader extends StatefulWidget {
  final String trainNumber;

  const _MyTrainLogbookLoader({super.key, required this.trainNumber});

  @override
  State<_MyTrainLogbookLoader> createState() => _MyTrainLogbookLoaderState();
}

class _MyTrainLogbookLoaderState extends State<_MyTrainLogbookLoader> {
  late final Future<FleetTrain?> _future = _findTrain(widget.trainNumber);

  Future<FleetTrain?> _findTrain(String trainNumber) async {
    final trains = await FleetRepository().getAllTrains();
    for (final t in trains) {
      if (t.number == trainNumber) return t;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<FleetTrain?>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        final train = snapshot.data;
        return TrainLogbookScreen(
          trainNumber: widget.trainNumber,
          modelGroup: train?.modelGroup ?? '',
          cars: train?.cars ?? const [],
        );
      },
    );
  }
}
