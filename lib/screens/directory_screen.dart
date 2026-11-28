import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../data/vcard_export.dart';
import '../models/contact.dart';
import '../providers/auth_provider.dart';
import '../providers/directory_provider.dart';
import '../utils/external_launch.dart';
import 'add_contact_screen.dart';
import 'directory_upload_screen.dart';

enum _RowType { group, letter, contact }

class _DirectoryRow {
  final _RowType type;
  final String? label;
  final Contact? contact;

  _DirectoryRow.group(this.label)
      : type = _RowType.group,
        contact = null;
  _DirectoryRow.letter(this.label)
      : type = _RowType.letter,
        contact = null;
  _DirectoryRow.contact(this.contact)
      : type = _RowType.contact,
        label = null;
}

class DirectoryScreen extends StatefulWidget {
  const DirectoryScreen({super.key});

  @override
  State<DirectoryScreen> createState() => _DirectoryScreenState();
}

class _DirectoryScreenState extends State<DirectoryScreen> {
  static const _groupHeaderHeight = 36.0;
  static const _letterHeaderHeight = 26.0;
  static const _contactRowHeight = 72.0;

  final _searchController = TextEditingController();
  final _listScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final provider = context.read<DirectoryProvider>();
      if (provider.contacts.isEmpty) provider.loadContacts();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _listScrollController.dispose();
    super.dispose();
  }

  void _clearSearch(DirectoryProvider provider) {
    _searchController.clear();
    provider.search('');
  }

  bool _isDriverOrTrainee(Contact c) =>
      (c.driverNumber != null && c.driverNumber!.isNotEmpty) ||
      (c.driverStatus != null && c.driverStatus!.isNotEmpty);

  List<Contact> _sortedByLastName(List<Contact> contacts) {
    final sorted = [...contacts];
    sorted.sort((a, b) {
      final byLast = a.lastName.toLowerCase().compareTo(b.lastName.toLowerCase());
      if (byLast != 0) return byLast;
      return a.firstName.toLowerCase().compareTo(b.firstName.toLowerCase());
    });
    return sorted;
  }

  String _letterFor(Contact c) {
    final trimmed = c.lastName.trim();
    return trimmed.isEmpty ? '#' : trimmed[0].toUpperCase();
  }

  /// Maszyniści i kursanci pierwsi, potem reszta; w obrębie każdej grupy
  /// alfabetycznie po nazwisku, z nagłówkami liter do bocznego indeksu.
  List<_DirectoryRow> _buildRows(List<Contact> contacts) {
    final drivers = _sortedByLastName(contacts.where(_isDriverOrTrainee).toList());
    final others = _sortedByLastName(contacts.where((c) => !_isDriverOrTrainee(c)).toList());

    final rows = <_DirectoryRow>[];
    void addGroup(String label, List<Contact> group) {
      if (group.isEmpty) return;
      rows.add(_DirectoryRow.group(label));
      String? currentLetter;
      for (final c in group) {
        final letter = _letterFor(c);
        if (letter != currentLetter) {
          currentLetter = letter;
          rows.add(_DirectoryRow.letter(letter));
        }
        rows.add(_DirectoryRow.contact(c));
      }
    }

    addGroup('Maszyniści i kursanci', drivers);
    addGroup('Pozostali', others);
    return rows;
  }

  double _heightFor(_RowType type) {
    switch (type) {
      case _RowType.group:
        return _groupHeaderHeight;
      case _RowType.letter:
        return _letterHeaderHeight;
      case _RowType.contact:
        return _contactRowHeight;
    }
  }

  void _jumpToLetter(List<_DirectoryRow> rows, String letter) {
    final index = rows.indexWhere((r) => r.type == _RowType.letter && r.label == letter);
    if (index == -1 || !_listScrollController.hasClients) return;
    var offset = 0.0;
    for (var i = 0; i < index; i++) {
      offset += _heightFor(rows[i].type);
    }
    _listScrollController.animateTo(
      offset.clamp(0, _listScrollController.position.maxScrollExtent),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  Future<void> _call(String mobile) async {
    final ok = await launchExternal(contactTelUri(mobile));
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nie udało się otworzyć telefonu')),
      );
    }
  }

  Future<void> _exportVcf(DirectoryProvider provider) async {
    final vcf = VCardExport.generate(provider.contacts);
    final bytes = utf8.encode(vcf);
    await Share.shareXFiles(
      [XFile.fromData(bytes, name: 'metro_kontakty.vcf', mimeType: 'text/vcard')],
      subject: 'Kontakty Metro',
      text: 'Otwórz plik, aby dodać kontakty do telefonu.',
    );
  }

  String _formatMobile(String mobile) {
    if (mobile.length != 9) return mobile;
    return '${mobile.substring(0, 3)} ${mobile.substring(3, 6)} ${mobile.substring(6)}';
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DirectoryProvider>();
    final auth = context.watch<AuthProvider>();
    // Spis telefonów (dodawanie, edycja, wgrywanie nowego) prowadzi
    // administrator aplikacji — flaga isAdmin, nie stanowisko.
    final isAdmin = auth.appUser?.isAdmin ?? false;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Spis telefonów'),
        actions: [
          if (provider.contacts.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.contacts),
              tooltip: 'Eksportuj do kontaktów (.vcf)',
              onPressed: () => _exportVcf(provider),
            ),
          if (isAdmin)
            IconButton(
              icon: const Icon(Icons.person_add),
              tooltip: 'Dodaj kontakt (administrator)',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const AddContactScreen()),
              ),
            ),
          if (isAdmin)
            IconButton(
              icon: const Icon(Icons.upload_file),
              tooltip: 'Wgraj nowy spis (administrator)',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const DirectoryUploadScreen()),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: ListenableBuilder(
              listenable: _searchController,
              builder: (context, _) {
                return TextField(
                  controller: _searchController,
                  decoration: InputDecoration(
                    labelText: 'Szukaj (nazwisko, imię, nr służbowy, nr M-sty)',
                    prefixIcon: const Icon(Icons.search),
                    border: const OutlineInputBorder(),
                    suffixIcon: _searchController.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear),
                            tooltip: 'Wyczyść',
                            onPressed: () => _clearSearch(provider),
                          ),
                  ),
                  onChanged: provider.search,
                );
              },
            ),
          ),
          if (provider.updatedAt != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                'Aktualizacja: ${DateFormat('dd.MM.yyyy HH:mm').format(provider.updatedAt!)}'
                '${provider.sourceFileName != null ? ' (${provider.sourceFileName})' : ''}',
                style: const TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ),
          const SizedBox(height: 4),
          Expanded(
            child: provider.isLoading
                ? const Center(child: CircularProgressIndicator())
                : provider.errorMessage != null
                    ? Center(child: Text(provider.errorMessage!))
                    : provider.contacts.isEmpty
                        ? Center(
                            child: Text(isAdmin
                                ? 'Brak spisu — dodaj kontakt albo wgraj plik przyciskiem u góry'
                                : 'Spis telefonów nie został jeszcze wgrany'),
                          )
                        : _buildList(provider, isAdmin: isAdmin),
          ),
        ],
      ),
    );
  }

  Future<void> _editContact(Contact contact) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => AddContactScreen(existing: contact)),
    );
  }

  Widget _buildList(DirectoryProvider provider, {required bool isAdmin}) {
    final isSearching = _searchController.text.trim().isNotEmpty;
    if (isSearching) {
      return ListView.builder(
        itemCount: provider.filteredContacts.length,
        itemBuilder: (context, index) {
          final c = provider.filteredContacts[index];
          return _ContactTile(
            contact: c,
            mobileLabel: _formatMobile(c.mobile),
            onCall: () => _call(c.mobile),
            onEdit: isAdmin ? () => _editContact(c) : null,
          );
        },
      );
    }

    final rows = _buildRows(provider.contacts);
    final letters = <String>[];
    for (final row in rows) {
      if (row.type == _RowType.letter && !letters.contains(row.label)) {
        letters.add(row.label!);
      }
    }

    return Stack(
      children: [
        ListView.builder(
          controller: _listScrollController,
          itemCount: rows.length,
          itemBuilder: (context, index) {
            final row = rows[index];
            switch (row.type) {
              case _RowType.group:
                return Container(
                  height: _groupHeaderHeight,
                  width: double.infinity,
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  color: Theme.of(context).colorScheme.primaryContainer,
                  child: Text(
                    row.label!,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).colorScheme.onPrimaryContainer,
                    ),
                  ),
                );
              case _RowType.letter:
                return Container(
                  height: _letterHeaderHeight,
                  width: double.infinity,
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  child: Text(
                    row.label!,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                  ),
                );
              case _RowType.contact:
                final c = row.contact!;
                return SizedBox(
                  height: _contactRowHeight,
                  child: _ContactTile(
                    contact: c,
                    mobileLabel: _formatMobile(c.mobile),
                    onCall: () => _call(c.mobile),
                    onEdit: isAdmin ? () => _editContact(c) : null,
                  ),
                );
            }
          },
        ),
        if (letters.length > 1)
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            child: _AlphabetIndex(
              letters: letters,
              onLetterSelected: (letter) => _jumpToLetter(rows, letter),
            ),
          ),
      ],
    );
  }
}

class _AlphabetIndex extends StatelessWidget {
  final List<String> letters;
  final ValueChanged<String> onLetterSelected;

  const _AlphabetIndex({required this.letters, required this.onLetterSelected});

  void _handleTouch(Offset localPosition, double itemHeight) {
    final index = (localPosition.dy / itemHeight).floor().clamp(0, letters.length - 1);
    onLetterSelected(letters[index]);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final itemHeight = constraints.maxHeight / letters.length;
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onVerticalDragUpdate: (details) => _handleTouch(details.localPosition, itemHeight),
          onTapUp: (details) => _handleTouch(details.localPosition, itemHeight),
          child: Container(
            width: 20,
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: letters
                  .map((l) => Expanded(
                        child: Text(
                          l,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold),
                        ),
                      ))
                  .toList(),
            ),
          ),
        );
      },
    );
  }
}

class _ContactTile extends StatelessWidget {
  final Contact contact;
  final String mobileLabel;
  final VoidCallback onCall;
  final VoidCallback? onEdit;

  const _ContactTile({
    required this.contact,
    required this.mobileLabel,
    required this.onCall,
    this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final subtitle = [
      'Nr ew. ${contact.evidenceNumber}',
      if (contact.driverNumber != null) 'Nr M-sty ${contact.driverNumber}',
      if (contact.driverStatus != null) contact.driverStatus!,
      if (contact.secondaryPhone != null) 'dod. ${contact.secondaryPhone}',
    ].join(' · ');

    return ListTile(
      leading: const CircleAvatar(
        backgroundImage: AssetImage('assets/images/metro_logo.png'),
      ),
      title: Text('${contact.lastName} ${contact.firstName}'),
      subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: onEdit,
      trailing: TextButton.icon(
        icon: const Icon(Icons.phone, size: 18),
        label: Text(mobileLabel),
        onPressed: onCall,
      ),
    );
  }
}
