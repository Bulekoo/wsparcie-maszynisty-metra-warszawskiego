import 'package:flutter_test/flutter_test.dart';

import 'package:maszynista_metra/models/capability.dart';
import 'package:maszynista_metra/models/staff_position.dart';
import 'package:maszynista_metra/models/user_role.dart';
import 'package:maszynista_metra/screens/admin_users_screen.dart';
import 'package:maszynista_metra/services/auth_service.dart';

AppUser _user(
  String lastName, {
  StaffPosition position = StaffPosition.maszynista,
  bool isAdmin = false,
  bool approved = true,
  String? email,
}) =>
    AppUser(
      uid: lastName,
      email: email ?? '${lastName.toLowerCase()}@example.com',
      // Konstruktor wciąż wymaga dawnej roli; filtr patrzy wyłącznie na access.
      role: UserRole.maszynista,
      firstName: 'Jan',
      lastName: lastName,
      approved: approved,
      access: UserAccess(position: position, isAdmin: isAdmin),
    );

List<String> _names(List<AppUser> users) => users.map((u) => u.lastName).toList();

void main() {
  final users = [
    _user('Adamski', position: StaffPosition.kierownik, isAdmin: true),
    _user('Bielak', position: StaffPosition.maszynista),
    _user('Cichy', position: StaffPosition.dyspozytorMetra),
    _user('Dudek', position: StaffPosition.warsztatowiec, isAdmin: true),
    _user('Ezop', position: StaffPosition.starszyMaszynista, approved: false),
    _user('Fijałek', position: StaffPosition.mistrzWarsztatu, email: 'warsztat@example.com'),
  ];

  test('bez filtrów: wszystkie konta, oczekujące na zatwierdzenie na górze', () {
    expect(_names(filterAccounts(users)), ['Ezop', 'Adamski', 'Bielak', 'Cichy', 'Dudek', 'Fijałek']);
  });

  test('filtr po grupie', () {
    expect(_names(filterAccounts(users, group: StaffGroup.maszynisci)), ['Ezop', 'Adamski', 'Bielak']);
    expect(_names(filterAccounts(users, group: StaffGroup.dyspozytura)), ['Cichy']);
    expect(_names(filterAccounts(users, group: StaffGroup.warsztat)), ['Dudek', 'Fijałek']);
  });

  test('filtr po stanowisku zawęża mocniej niż grupa', () {
    expect(_names(filterAccounts(users, position: StaffPosition.warsztatowiec)), ['Dudek']);
    expect(
      _names(filterAccounts(users, group: StaffGroup.warsztat, position: StaffPosition.mistrzWarsztatu)),
      ['Fijałek'],
    );
    expect(filterAccounts(users, position: StaffPosition.inspektor), isEmpty);
  });

  test('administratorzy to flaga, nie stanowisko — filtr działa w poprzek grup i łączy się z grupą', () {
    expect(_names(filterAccounts(users, adminsOnly: true)), ['Adamski', 'Dudek']);
    expect(_names(filterAccounts(users, adminsOnly: true, group: StaffGroup.warsztat)), ['Dudek']);
    expect(filterAccounts(users, adminsOnly: true, group: StaffGroup.dyspozytura), isEmpty);
  });

  test('wyszukiwanie po nazwisku i e-mailu działa razem z filtrami', () {
    expect(_names(filterAccounts(users, query: 'BIEL')), ['Bielak']);
    expect(_names(filterAccounts(users, query: ' warsztat@ ')), ['Fijałek']);
    expect(_names(filterAccounts(users, query: 'jan', group: StaffGroup.dyspozytura)), ['Cichy']);
    expect(filterAccounts(users, query: 'biel', group: StaffGroup.warsztat), isEmpty);
  });

  test('kolejność alfabetyczna zostaje także przy długiej liście', () {
    // Powyżej ok. 32 elementów List.sort przestaje być stabilny — dawne
    // „oczekujące na górę” przez sort mieszało wtedy nazwiska.
    final many = [
      for (var i = 0; i < 80; i++) _user('Nazwisko${i.toString().padLeft(2, '0')}', approved: i % 7 != 0),
    ];
    final result = _names(filterAccounts(many));
    final pending = [for (var i = 0; i < 80; i += 7) 'Nazwisko${i.toString().padLeft(2, '0')}'];
    final approved = [
      for (var i = 0; i < 80; i++)
        if (i % 7 != 0) 'Nazwisko${i.toString().padLeft(2, '0')}',
    ];
    expect(result, [...pending, ...approved]);
  });
}
