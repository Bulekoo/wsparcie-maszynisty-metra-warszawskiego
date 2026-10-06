import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/models/user_role.dart';
import 'package:maszynista_metra/services/admin_service.dart';

Future<void> _update(AdminService service, String uid, String serviceNumber) => service.updateUser(
      uid,
      role: UserRole.maszynista,
      firstName: 'Jan',
      lastName: 'Kowalski',
      serviceNumber: serviceNumber,
      licenseNumber: '111',
      phoneNumber: '600100200',
      approved: true,
      isBetaTester: false,
      canUseBreakPlanner: false,
    );

void main() {
  late FakeFirebaseFirestore firestore;
  late AdminService service;

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    service = AdminService(firestore: firestore);
    await firestore.collection('users').doc('u1').set({
      'email': '1234@maszynista.local',
      'role': 'maszynista',
      'serviceNumber': '1234',
    });
    await firestore.collection('login_lookup').doc('1234').set({
      'uid': 'u1',
      'email': '1234@maszynista.local',
    });
  });

  test('F002: zmiana numeru służbowego przenosi wpis login_lookup pod nowy numer', () async {
    await _update(service, 'u1', '1243');

    final moved = await firestore.collection('login_lookup').doc('1243').get();
    expect(moved.exists, isTrue, reason: 'nowym numerem musi dać się zalogować');
    expect(moved.data()!['uid'], 'u1');
    expect(moved.data()!['email'], '1234@maszynista.local',
        reason: 'konto Auth nadal ma stary pseudo-adres — to on jest loginem pod spodem');

    final old = await firestore.collection('login_lookup').doc('1234').get();
    expect(old.exists, isFalse, reason: 'stary numer nie może dalej logować przez osierocony wpis');

    final user = await firestore.collection('users').doc('u1').get();
    expect(user.data()!['serviceNumber'], '1243');
  });

  test('F002: przeniesiony wpis zachowuje już potwierdzony prawdziwy e-mail', () async {
    await firestore.collection('login_lookup').doc('1234').set({
      'uid': 'u1',
      'email': 'jan@example.com',
    });

    await _update(service, 'u1', '1243');

    final moved = await firestore.collection('login_lookup').doc('1243').get();
    expect(moved.data()!['email'], 'jan@example.com');
  });

  test('F002: numer zajęty przez inne konto — odmowa, bez przepinania cudzego logowania', () async {
    await firestore.collection('login_lookup').doc('1243').set({
      'uid': 'u2',
      'email': '1243@maszynista.local',
    });

    await expectLater(_update(service, 'u1', '1243'), throwsA(isA<ServiceNumberTakenException>()));

    final other = await firestore.collection('login_lookup').doc('1243').get();
    expect(other.data()!['uid'], 'u2');
    final old = await firestore.collection('login_lookup').doc('1234').get();
    expect(old.exists, isTrue);
    final user = await firestore.collection('users').doc('u1').get();
    expect(user.data()!['serviceNumber'], '1234', reason: 'profil i wpis idą jednym batchem');
  });

  test('F002: bez starego wpisu, ale z pseudo-adresem — tworzy wpis pod nowym numerem', () async {
    await firestore.collection('login_lookup').doc('1234').delete();

    await _update(service, 'u1', '1243');

    final created = await firestore.collection('login_lookup').doc('1243').get();
    expect(created.exists, isTrue);
    expect(created.data()!['email'], '1234@maszynista.local');
  });

  test('F002: ten sam numer — login_lookup nietknięty', () async {
    await _update(service, 'u1', '1234');

    final same = await firestore.collection('login_lookup').doc('1234').get();
    expect(same.exists, isTrue);
    expect(same.data()!['uid'], 'u1');
  });
}
