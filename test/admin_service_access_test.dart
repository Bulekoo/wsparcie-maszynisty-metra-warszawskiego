import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/staff_position.dart';
import 'package:maszynista_metra/services/admin_service.dart';
import 'package:maszynista_metra/services/auth_service.dart';

Future<void> _save(AdminService service, String uid, UserAccess access) => service.updateUser(
      uid,
      access: access,
      firstName: 'Jan',
      lastName: 'Kowalski',
      serviceNumber: '1234',
      licenseNumber: '111',
      phoneNumber: '600100200',
      approved: true,
    );

void main() {
  late FakeFirebaseFirestore firestore;
  late AdminService service;

  Future<Map<String, dynamic>> rawDoc(String uid) async =>
      (await firestore.collection('users').doc(uid).get()).data()!;

  Future<AppUser> listed(String uid) async =>
      (await service.listUsers()).singleWhere((u) => u.uid == uid);

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    service = AdminService(firestore: firestore);
    // Konto sprzed stanowisk: tylko dawne pole `role`.
    await firestore.collection('users').doc('u1').set({
      'email': '1234@maszynista.local',
      'role': 'maszynista',
      'serviceNumber': '1234',
      'authorizations': const <Map<String, dynamic>>[],
    });
    await firestore.collection('login_lookup').doc('1234').set({
      'uid': 'u1',
      'email': '1234@maszynista.local',
    });
  });

  group('AdminService.updateUser — pola dostępu', () {
    test('każde stanowisko, z flagą administratora i bez: zapis i odczyt dają to samo', () async {
      for (final position in StaffPosition.values) {
        for (final admin in [false, true]) {
          final access = UserAccess(position: position, isAdmin: admin);
          await _save(service, 'u1', access);

          final doc = await rawDoc('u1');
          expect(doc['position'], position.code);
          expect(doc['isAdmin'], admin);
          expect(doc['extraCapabilities'], isEmpty);

          final user = await listed('u1');
          expect(user.position, position, reason: position.code);
          expect(user.isAdmin, admin, reason: position.code);
          expect(user.access.extra, isEmpty);
          expect(user.access.effective, access.effective, reason: position.code);
        }
      }
    });

    test('dawne pola są zapisywane razem z nowymi — starsze wersje aplikacji i reguły czytają tylko je', () async {
      await _save(
        service,
        'u1',
        const UserAccess(
          position: StaffPosition.mistrzPlacht,
          extra: {Capability.experimental, Capability.useBreakPlanner},
        ),
      );
      var doc = await rawDoc('u1');
      expect(doc['role'], 'instruktor', reason: 'poziom dawnej roli dla Mistrza Płacht');
      expect(doc['canUseBreakPlanner'], isTrue);
      expect(doc['isBetaTester'], isTrue);

      await _save(service, 'u1', const UserAccess(position: StaffPosition.dyspozytorMetra));
      doc = await rawDoc('u1');
      expect(doc['role'], 'maszynista');
      expect(doc['canUseBreakPlanner'], isFalse, reason: 'odebrane nadanie musi zniknąć także z dawnego pola');
      expect(doc['isBetaTester'], isFalse);

      // Reguły sprzed stanowisk rozpoznają administratora wyłącznie po
      // role == 'administrator' — bez tego nowy administrator nie mógłby
      // nic zapisać do czasu wdrożenia nowych reguł.
      await _save(service, 'u1', const UserAccess(position: StaffPosition.warsztatowiec, isAdmin: true));
      doc = await rawDoc('u1');
      expect(doc['role'], 'administrator');
      expect(doc['position'], 'warsztatowiec');
    });

    test('uprawnienia nadane indywidualnie: zapisane kodami, odczytane jako extra', () async {
      for (final capability in Capability.values) {
        await _save(service, 'u1', UserAccess(position: StaffPosition.warsztatowiec, extra: {capability}));

        expect((await rawDoc('u1'))['extraCapabilities'], [capability.code]);
        final user = await listed('u1');
        expect(user.access.extra, {capability});
        expect(user.can(capability), isTrue, reason: capability.code);
      }
    });

    test('odebranie wszystkich nadań czyści listę, zamiast zostawić starą', () async {
      await _save(service, 'u1', const UserAccess(extra: {Capability.manageTraffic, Capability.experimental}));
      await _save(service, 'u1', const UserAccess());

      expect((await rawDoc('u1'))['extraCapabilities'], isEmpty);
      final user = await listed('u1');
      expect(user.access.effective, {Capability.drive});
    });

    test('zapis dostępu nie rusza reszty dokumentu ani wpisu logowania', () async {
      await firestore.collection('users').doc('u1').update({
        'mustChangePassword': true,
        'homeStationCode': 'A1',
      });

      await _save(service, 'u1', const UserAccess(position: StaffPosition.kierownik));

      final doc = await rawDoc('u1');
      expect(doc['email'], '1234@maszynista.local');
      expect(doc['mustChangePassword'], isTrue);
      expect(doc['homeStationCode'], 'A1');
      expect(doc['firstName'], 'Jan');
      final lookup = await firestore.collection('login_lookup').doc('1234').get();
      expect(lookup.data()!['uid'], 'u1');
    });
  });

  group('AdminService.listUsers — konta sprzed stanowisk', () {
    test('dawny administrator jest administratorem aplikacji; dawny instruktor ma stanowisko instruktora', () async {
      await firestore.collection('users').doc('admin').set({'email': 'a@example.com', 'role': 'administrator'});
      await firestore.collection('users').doc('instr').set({
        'email': 'i@example.com',
        'role': 'instruktor',
        'canUseBreakPlanner': true,
        'isBetaTester': true,
      });

      final admin = await listed('admin');
      expect(admin.isAdmin, isTrue);
      expect(admin.position, StaffPosition.maszynista, reason: 'dawna rola nie mówiła, na jakim jest stanowisku');

      final instr = await listed('instr');
      expect(instr.isAdmin, isFalse);
      expect(instr.position, StaffPosition.instruktor);
      expect(instr.access.extra, {Capability.useBreakPlanner, Capability.experimental});

      final plain = await listed('u1');
      expect(plain.position, StaffPosition.maszynista);
      expect(plain.access.effective, {Capability.drive});
    });
  });
}
