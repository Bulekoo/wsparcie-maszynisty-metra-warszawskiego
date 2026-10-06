import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maszynista_metra/utils/external_launch.dart';
import 'package:url_launcher/url_launcher.dart';

void main() {
  group('contactPhoneE164', () {
    test('9 cyfr ze spisu dostaje prefiks +48', () {
      expect(contactPhoneE164('501234567'), '+48501234567');
    });

    test('spacje i myślniki z OCR/ręcznych wpisów są usuwane', () {
      expect(contactPhoneE164('501 234 567'), '+48501234567');
      expect(contactPhoneE164('501-234-567'), '+48501234567');
    });

    test('numer już z prefiksem +48 nie dostaje go drugi raz', () {
      expect(contactPhoneE164('+48 501 234 567'), '+48501234567');
      expect(contactPhoneE164('48501234567'), '+48501234567');
    });

    test('prefiks 0048 jest zamieniany na +48', () {
      expect(contactPhoneE164('0048501234567'), '+48501234567');
    });

    test('numer o innej długości zostaje bez prefiksu', () {
      // 7-cyfrowy numer wewnętrzny/stacjonarny bez kierunkowego — nie
      // udajemy, że to komórka.
      expect(contactPhoneE164('1234567'), '1234567');
      expect(contactPhoneE164(''), '');
    });
  });

  group('contactTelUri / contactSmsUri', () {
    test('budują URI ze schematem tel/sms i numerem E.164', () {
      expect(contactTelUri('501234567').toString(), 'tel:+48501234567');
      expect(contactSmsUri('501 234 567').toString(), 'sms:+48501234567');
    });
  });

  group('launchExternal', () {
    final uri = Uri.parse('tel:+48501234567');

    test('przekazuje wynik launchera', () async {
      expect(
        await launchExternal(uri, launcher: (_, {mode = LaunchMode.platformDefault}) async => true),
        isTrue,
      );
      expect(
        await launchExternal(uri, launcher: (_, {mode = LaunchMode.platformDefault}) async => false),
        isFalse,
      );
    });

    test('wyjątek platformy (brak aplikacji) traktuje jak porażkę, nie rzuca', () async {
      final result = await launchExternal(
        uri,
        launcher: (_, {mode = LaunchMode.platformDefault}) async =>
            throw PlatformException(code: 'ACTIVITY_NOT_FOUND'),
      );
      expect(result, isFalse);
    });

    test('przekazuje żądany tryb otwarcia do launchera', () async {
      LaunchMode? seen;
      await launchExternal(
        uri,
        mode: LaunchMode.externalApplication,
        launcher: (_, {mode = LaunchMode.platformDefault}) async {
          seen = mode;
          return true;
        },
      );
      expect(seen, LaunchMode.externalApplication);
    });
  });
}
