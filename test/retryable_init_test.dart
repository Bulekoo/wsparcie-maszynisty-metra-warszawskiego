import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/utils/retryable_init.dart';

void main() {
  group('F165: inicjalizacja wtyczki powiadomień', () {
    test('po nieudanej próbie kolejne wywołanie ponawia inicjalizację', () async {
      var calls = 0;
      final init = RetryableInit(() async {
        calls++;
        if (calls == 1) throw StateError('kanał platformowy jeszcze nie gotowy');
      });

      await expectLater(init.run(), throwsStateError);
      expect(init.isDone, isFalse);

      await init.run();
      expect(calls, 2, reason: 'drugie wywołanie musi spróbować od nowa, nie pominąć init');
      expect(init.isDone, isTrue);
    });

    test('udana inicjalizacja wykonuje się tylko raz', () async {
      var calls = 0;
      final init = RetryableInit(() async => calls++);
      await init.run();
      await init.run();
      await init.run();
      expect(calls, 1);
    });

    test('równoległe wywołania w trakcie dzielą jedną próbę', () async {
      var calls = 0;
      final gate = Completer<void>();
      final init = RetryableInit(() async {
        calls++;
        await gate.future;
      });
      final a = init.run();
      final b = init.run();
      gate.complete();
      await Future.wait([a, b]);
      expect(calls, 1);
    });
  });
}
