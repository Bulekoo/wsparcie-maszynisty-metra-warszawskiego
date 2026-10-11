import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../data/repositories/departure_confirmation_repository.dart';
import '../data/repositories/fleet_repository.dart';
import '../data/repositories/incident_repository.dart';
import '../data/repositories/shift_repository.dart';
import '../models/crew_roster.dart';
import '../models/incident.dart';
import '../models/shift.dart';
import '../models/user_role.dart';
import '../services/crew_roster_sync_service.dart';
import '../services/motion_permission_service.dart';
import '../services/motion_settings_service.dart';
import '../services/sensor_recorder_service.dart';
import '../services/shift_motion_sample_sync_service.dart';
import '../services/shift_motion_sampling_service.dart';
import '../utils/crew_roster_matching.dart';
import '../utils/roster_codes.dart';

class ShiftProvider extends ChangeNotifier {
  final _repository = ShiftRepository();
  final _confirmationRepo = DepartureConfirmationRepository();
  final _incidentRepo = IncidentRepository();
  final _crewRosterSync = CrewRosterSyncService();
  final _motionSampling = ShiftMotionSamplingService();
  final _motionPermission = MotionPermissionService();
  final _motionSettings = MotionSettingsService();
  final _motionSampleSync = ShiftMotionSampleSyncService();
  static final _timeFormat = DateFormat('HH:mm:ss');
  static final _dateFormat = DateFormat('yyyy-MM-dd');

  Shift? activeShift;
  bool isLoading = false;
  String? errorMessage;

  StreamSubscription<CrewRoster?>? _rosterSub;
  String? _liveTrainNumber;
  Timer? _motionSyncTimer;

  /// Nagrywanie płynności jazdy jest najlepszego wysiłku i nie może
  /// blokować/przerywać rozpoczynania służby — brak zgody na czujnik po
  /// prostu oznacza brak wykresu dla tej służby (patrz ShiftSmoothnessScreen).
  Future<void> _startMotionSampling(Shift shift) async {
    final granted = await _motionPermission.requestIfNeeded();
    if (!granted) return;
    final axis = await _motionSettings.getAxis();
    final axisInverted = await _motionSettings.getAxisInverted();
    _motionSampling.start(shift.id, axis: axis, axisInverted: axisInverted);
    _motionSyncTimer?.cancel();
    _motionSyncTimer = Timer.periodic(
      const Duration(minutes: 5),
      (_) => unawaited(
        _motionSampleSync.sync(shiftId: shift.id, uid: shift.uid, line: shift.lineName),
      ),
    );
  }

  /// Diagnostyczne nagrywanie wszystkich czujników (patrz
  /// SensorRecorderService) — tylko gdy włączone w ustawieniach rejestratora.
  /// Publiczne, bo ekran rejestratora włącza je też w trakcie trwającej
  /// służby. Najlepszego wysiłku, jak próbkowanie płynności wyżej.
  Future<void> startSensorRecordingIfEnabled() async {
    final shift = activeShift;
    if (shift == null || !SensorRecorderService.isSupported) return;
    if (!await SensorRecorderService.isEnabled()) return;
    try {
      final trainNumber = currentTrainNumber;
      String? modelGroup;
      if (trainNumber != null && trainNumber.isNotEmpty) {
        modelGroup = (await FleetRepository().findTrainByNumber(trainNumber))?.modelGroup;
      }
      await SensorRecorderService.instance.start(
        shiftId: shift.id,
        meta: {
          'line': shift.lineName,
          'dayType': shift.dayTypeCode,
          'obieg': shift.obiegNumber,
          'trainNumber': trainNumber,
          'trainModelGroup': modelGroup,
          'role': shift.role.name,
        },
      );
    } catch (_) {}
  }

  void _stopMotionSampling(Shift? shift) {
    unawaited(SensorRecorderService.instance.stop());
    _motionSampling.stop();
    _motionSyncTimer?.cancel();
    _motionSyncTimer = null;
    if (shift != null) {
      unawaited(_motionSampleSync.sync(shiftId: shift.id, uid: shift.uid, line: shift.lineName));
    }
  }

  /// Aktualny numer pociągu drużyny tej osoby na dzisiejszej (żywej)
  /// płachcie — a nie ten zamrożony na dokumencie służby przy jej
  /// rozpoczęciu (patrz Shift.trainNumber). Dzięki temu zmiana numeru przez
  /// instruktora w trakcie służby jest widoczna od razu, bez kończenia i
  /// ponownego rozpoczynania służby. Spada do zamrożonej wartości, gdy nie
  /// da się dopasować drużyny na żywo (np. brak numeru służbowego na
  /// płachcie, płachta jeszcze nie doczytana).
  String? get currentTrainNumber =>
      _liveTrainNumber ?? activeShift?.trainNumber;

  void _watchRoster(Shift? shift) {
    _rosterSub?.cancel();
    _rosterSub = null;
    _liveTrainNumber = null;
    final serviceNumber = shift?.serviceNumber;
    if (shift == null || serviceNumber == null || serviceNumber.isEmpty) return;
    _rosterSub = _crewRosterSync
        .watch(line: shift.lineName, date: _dateFormat.format(shift.startedAt))
        .listen((roster) {
          final team = roster == null
              ? null
              : findTeamForServiceNumber(roster, serviceNumber);
          final train = team == null ? '' : trainPart(team.obiegAndTrain);
          _liveTrainNumber = train.isEmpty ? null : train;
          notifyListeners();
        });
  }

  Future<void> loadActiveShift(String uid) async {
    isLoading = true;
    notifyListeners();
    try {
      activeShift = await _repository.getActiveShiftForUser(uid);
      _watchRoster(activeShift);
      final shift = activeShift;
      if (shift != null) {
        // Po kolei — dwa równoległe zapytania o zgody permission_handler
        // kończą się błędem "request already running".
        unawaited(_startMotionSampling(shift).whenComplete(startSensorRecordingIfEnabled));
      }
    } catch (e) {
      errorMessage = 'Nie udało się wczytać aktywnej służby';
    }
    isLoading = false;
    notifyListeners();
  }

  Future<bool> startShift({
    required String uid,
    required String driverName,
    required UserRole role,
    required int lineId,
    required String lineName,
    String? dayTypeCode,
    String? obiegNumber,
    String? trainNumber,
    String? serviceNumber,
    int? preChecklistDone,
    int? preChecklistTotal,
  }) async {
    errorMessage = null;
    try {
      final id = await _repository.startShift(
        uid: uid,
        driverName: driverName,
        role: role,
        lineId: lineId,
        lineName: lineName,
        dayTypeCode: dayTypeCode,
        obiegNumber: obiegNumber,
        trainNumber: trainNumber,
        serviceNumber: serviceNumber,
        preChecklistDone: preChecklistDone,
        preChecklistTotal: preChecklistTotal,
      );
      activeShift = await _repository.getShift(id);
      _watchRoster(activeShift);
      final shift = activeShift;
      if (shift != null) {
        // Po kolei — dwa równoległe zapytania o zgody permission_handler
        // kończą się błędem "request already running".
        unawaited(_startMotionSampling(shift).whenComplete(startSensorRecordingIfEnabled));
      }
      notifyListeners();
      return true;
    } catch (e) {
      errorMessage = 'Nie udało się rozpocząć służby';
      notifyListeners();
      return false;
    }
  }

  Future<Shift?> endShift({
    int? postChecklistDone,
    int? postChecklistTotal,
    String? instructorNotes,
  }) async {
    final shift = activeShift;
    if (shift == null) return null;
    errorMessage = null;
    try {
      final confirmations = await _confirmationRepo.getConfirmationsForShift(
        shift.id,
      );
      final departures = confirmations
          .map(
            (c) => ShiftDeparture(
              stationName: c.stationName,
              scheduledLabel: _timeFormat.format(
                DateTime(2000).add(
                  Duration(seconds: (c.actualSeconds - c.deltaSeconds) % 86400),
                ),
              ),
              actualLabel: _timeFormat.format(
                DateTime(2000).add(Duration(seconds: c.actualSeconds % 86400)),
              ),
              deltaSeconds: c.deltaSeconds,
            ),
          )
          .toList();

      final localIncidents = await _incidentRepo.getIncidentsForShift(shift.id);
      final incidents = localIncidents
          .map(
            (i) => ShiftIncidentSummary(
              categoryLabel: i.category.label,
              severityLabel: i.severity.label,
              location: i.location,
              description: i.description,
              timestamp: i.timestamp,
            ),
          )
          .toList();

      await _repository.endShift(
        shiftId: shift.id,
        departures: departures,
        incidents: incidents,
        postChecklistDone: postChecklistDone,
        postChecklistTotal: postChecklistTotal,
        instructorNotes: instructorNotes,
      );
      final ended = await _repository.getShift(shift.id);
      _stopMotionSampling(shift);
      activeShift = null;
      _watchRoster(null);
      notifyListeners();
      return ended;
    } catch (e) {
      errorMessage = 'Nie udało się zakończyć służby';
      notifyListeners();
      return null;
    }
  }

  @override
  void dispose() {
    _rosterSub?.cancel();
    _motionSampling.dispose();
    _motionSyncTimer?.cancel();
    super.dispose();
  }
}
