import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/models/line_speed_restriction.dart';
import 'package:maszynista_metra/utils/line_speed_restriction_matching.dart';
import 'package:maszynista_metra/utils/station_direction.dart';

LineSpeedRestriction _restriction({
  String id = 'r1',
  String from = 'A1',
  String to = 'A2',
  StationTrack track = StationTrack.ascending,
  int speedKmh = 40,
}) => LineSpeedRestriction(
      id: id,
      line: 'M1',
      fromStationCode: from,
      toStationCode: to,
      segmentCode: 'A1',
      track: track,
      speedKmh: speedKmh,
      reportedByUid: 'u1',
      reportedByName: 'Test',
      reportedByRole: 'maszynista',
      createdAt: DateTime(2026, 1, 1),
    );

void main() {
  group('restrictionMatchesLeg', () {
    test('matches when from/to are in the same order as the leg', () {
      final r = _restriction(from: 'A1', to: 'A2');
      expect(
        restrictionMatchesLeg(restriction: r, fromStationCode: 'A1', toStationCode: 'A2', track: StationTrack.ascending),
        isTrue,
      );
    });

    test('matches when from/to are reversed relative to the leg (restriction direction-agnostic)', () {
      final r = _restriction(from: 'A1', to: 'A2');
      expect(
        restrictionMatchesLeg(restriction: r, fromStationCode: 'A2', toStationCode: 'A1', track: StationTrack.ascending),
        isTrue,
      );
    });

    test('does not match a different pair of stations', () {
      final r = _restriction(from: 'A1', to: 'A2');
      expect(
        restrictionMatchesLeg(restriction: r, fromStationCode: 'A3', toStationCode: 'A4', track: StationTrack.ascending),
        isFalse,
      );
    });

    test('does not match when track differs', () {
      final r = _restriction(from: 'A1', to: 'A2', track: StationTrack.ascending);
      expect(
        restrictionMatchesLeg(restriction: r, fromStationCode: 'A1', toStationCode: 'A2', track: StationTrack.descending),
        isFalse,
      );
    });

    test('matches regardless of track when track is unknown (null)', () {
      final r = _restriction(from: 'A1', to: 'A2', track: StationTrack.descending);
      expect(
        restrictionMatchesLeg(restriction: r, fromStationCode: 'A1', toStationCode: 'A2', track: null),
        isTrue,
      );
    });
  });

  group('lowestRestrictedSpeedKmhForLeg', () {
    test('returns null when nothing matches', () {
      final result = lowestRestrictedSpeedKmhForLeg(
        restrictions: [_restriction(from: 'A5', to: 'A6')],
        fromStationCode: 'A1',
        toStationCode: 'A2',
        track: StationTrack.ascending,
      );
      expect(result, isNull);
    });

    test('returns the single matching speed', () {
      final result = lowestRestrictedSpeedKmhForLeg(
        restrictions: [_restriction(from: 'A1', to: 'A2', speedKmh: 30)],
        fromStationCode: 'A1',
        toStationCode: 'A2',
        track: StationTrack.ascending,
      );
      expect(result, 30);
    });

    test('returns the lowest speed among several matching restrictions', () {
      final result = lowestRestrictedSpeedKmhForLeg(
        restrictions: [
          _restriction(id: 'r1', from: 'A1', to: 'A2', speedKmh: 40),
          _restriction(id: 'r2', from: 'A1', to: 'A2', speedKmh: 20),
          _restriction(id: 'r3', from: 'A1', to: 'A2', speedKmh: 35),
        ],
        fromStationCode: 'A1',
        toStationCode: 'A2',
        track: StationTrack.ascending,
      );
      expect(result, 20);
    });
  });
}
