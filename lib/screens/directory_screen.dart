import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/vcard_export.dart';
import '../models/contact.dart';
import '../models/user_role.dart';
import '../providers/auth_provider.dart';
import '../providers/directory_provider.dart';
import 'directory_upload_screen.dart';

class DirectoryScreen extends StatefulWidget {
  const DirectoryScreen({super.key});

  @override
  State<DirectoryScreen> createState() => _DirectoryScreenState();
}

class _DirectoryScreenState extends State<DirectoryScreen> {
  final _searchController = TextEditingController();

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
    super.dispose();
  }

  void _clearSearch(DirectoryProvider provider) {
    _searchController.clear();
    provider.search('');
  }

  Future<void> _call(String mobile) async {
    final uri = Uri.parse('tel:+48$mobile');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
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
    final isAdmin = auth.appUser?.role == UserRole.administrator;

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
                    labelText: 'Szukaj (nazwisko, imię, numer)',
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
                                ? 'Brak spisu — wgraj plik przyciskiem u góry'
                                : 'Spis telefonów nie został jeszcze wgrany'),
                          )
                        : ListView.builder(
                            itemCount: provider.filteredContacts.length,
                            itemBuilder: (context, index) {
                              final c = provider.filteredContacts[index];
                              return _ContactTile(
                                contact: c,
                                mobileLabel: _formatMobile(c.mobile),
                                onCall: () => _call(c.mobile),
                              );
                            },
                          ),
          ),
        ],
      ),
    );
  }
}

class _ContactTile extends StatelessWidget {
  final Contact contact;
  final String mobileLabel;
  final VoidCallback onCall;

  const _ContactTile({
    required this.contact,
    required this.mobileLabel,
    required this.onCall,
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
      leading: CircleAvatar(
        child: Text(
          '${contact.firstName.isNotEmpty ? contact.firstName[0] : ''}'
          '${contact.lastName.isNotEmpty ? contact.lastName[0] : ''}',
        ),
      ),
      title: Text('${contact.lastName} ${contact.firstName}'),
      subtitle: Text(subtitle),
      trailing: TextButton.icon(
        icon: const Icon(Icons.phone, size: 18),
        label: Text(mobileLabel),
        onPressed: onCall,
      ),
    );
  }
}
