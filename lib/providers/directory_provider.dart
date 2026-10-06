import 'package:flutter/foundation.dart';

import '../data/repositories/directory_repository.dart';
import '../models/contact.dart';
import '../utils/evidence_number.dart';

class DirectoryProvider extends ChangeNotifier {
  final _repository = DirectoryRepository();

  List<Contact> contacts = [];
  DateTime? updatedAt;
  String? sourceFileName;
  bool isLoading = false;
  String? errorMessage;

  String _searchQuery = '';

  List<Contact> get filteredContacts {
    if (_searchQuery.isEmpty) return contacts;
    final q = _searchQuery.toLowerCase();
    return contacts.where((c) {
      return c.lastName.toLowerCase().contains(q) ||
          c.firstName.toLowerCase().contains(q) ||
          c.evidenceNumber.contains(q) ||
          (c.driverNumber?.contains(q) ?? false);
    }).toList();
  }

  Future<void> loadContacts() async {
    isLoading = true;
    errorMessage = null;
    notifyListeners();
    try {
      final snapshot = await _repository.getContacts();
      contacts = snapshot.contacts;
      updatedAt = snapshot.updatedAt;
      sourceFileName = snapshot.sourceFileName;
    } catch (e) {
      errorMessage = 'Nie udało się pobrać spisu telefonów';
    }
    isLoading = false;
    notifyListeners();
  }

  void search(String query) {
    _searchQuery = query.trim();
    notifyListeners();
  }

  Future<bool> replaceContacts(
    List<Contact> newContacts, {
    required String updatedByUid,
    required String sourceFileName,
  }) async {
    try {
      await _repository.replaceContacts(
        newContacts,
        updatedByUid: updatedByUid,
        sourceFileName: sourceFileName,
      );
      await loadContacts();
      return true;
    } catch (e) {
      errorMessage = 'Nie udało się zapisać spisu (tylko administrator może aktualizować)';
      notifyListeners();
      return false;
    }
  }

  /// Dodaje pojedynczy kontakt ręcznie z panelu administratora. Zwraca błąd,
  /// jeśli numer ewidencyjny już istnieje w spisie (musi być unikalny —
  /// to na nim opiera się m.in. zakładanie kont, patrz AccountProvisioningService).
  Future<bool> addContact(Contact contact, {required String updatedByUid}) async {
    final duplicate = contacts.any((c) => _sameEvidenceNumber(c.evidenceNumber, contact.evidenceNumber));
    if (duplicate) {
      errorMessage = 'Kontakt z numerem ewidencyjnym ${contact.evidenceNumber} już istnieje';
      notifyListeners();
      return false;
    }
    try {
      await _repository.addContact(contact, updatedByUid: updatedByUid);
      await loadContacts();
      return true;
    } catch (e) {
      errorMessage = 'Nie udało się dodać kontaktu (tylko administrator może edytować spis)';
      notifyListeners();
      return false;
    }
  }

  /// Edytuje istniejący kontakt (np. poprawka literówki, zmiana numeru
  /// telefonu). [original] to wpis sprzed edycji — po nim szukamy, którą
  /// pozycję w spisie podmienić, na wypadek gdyby [updated] zmieniał też
  /// numer ewidencyjny.
  Future<bool> updateContact(
    Contact original,
    Contact updated, {
    required String updatedByUid,
  }) async {
    final duplicate = !_sameEvidenceNumber(original.evidenceNumber, updated.evidenceNumber) &&
        contacts.any((c) => _sameEvidenceNumber(c.evidenceNumber, updated.evidenceNumber));
    if (duplicate) {
      errorMessage = 'Kontakt z numerem ewidencyjnym ${updated.evidenceNumber} już istnieje';
      notifyListeners();
      return false;
    }
    try {
      await _repository.updateContact(original: original, updated: updated, updatedByUid: updatedByUid);
      await loadContacts();
      return true;
    } catch (e) {
      errorMessage = 'Nie udało się zapisać zmian (tylko administrator może edytować spis)';
      notifyListeners();
      return false;
    }
  }

  /// Szuka numeru telefonu po imieniu i nazwisku (na potrzeby auto-uzupełniania profilu).
  String? findMobileByName(String firstName, String lastName) {
    final key = '${firstName.trim().toLowerCase()}|${lastName.trim().toLowerCase()}';
    for (final c in contacts) {
      if (c.nameKey == key) return c.mobile;
    }
    return null;
  }

  /// Szuka kontaktu po numerze ewidencyjnym (numerze służbowym), na potrzeby
  /// auto-uzupełniania profilu.
  Contact? findByEvidenceNumber(String evidenceNumber) {
    final key = evidenceNumber.trim();
    if (key.isEmpty) return null;
    for (final c in contacts) {
      if (_sameEvidenceNumber(c.evidenceNumber, key)) return c;
    }
    return null;
  }

  // '123' i '0123' to ta sama osoba — starsze ręczne wpisy mogły trafić do
  // spisu bez zer wiodących, a numer z płachty/OCR/konta zawsze ma 4 cyfry.
  static bool _sameEvidenceNumber(String a, String b) =>
      normalizeEvidenceNumber(a) == normalizeEvidenceNumber(b);
}
