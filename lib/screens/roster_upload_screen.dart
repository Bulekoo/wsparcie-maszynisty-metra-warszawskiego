import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repositories/roster_repository.dart';
import '../providers/auth_provider.dart';
import '../providers/roster_provider.dart';

const _monthNames = [
  'stycznia',
  'lutego',
  'marca',
  'kwietnia',
  'maja',
  'czerwca',
  'lipca',
  'sierpnia',
  'września',
  'października',
  'listopada',
  'grudnia',
];

const _lines = ['M1', 'M2'];

const _contentTypesByExtension = {
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
};

String _suggestedLabel(String line) {
  final now = DateTime.now();
  return 'Grafik ${_monthNames[now.month - 1]} ${now.year} – $line';
}

class RosterUploadScreen extends StatefulWidget {
  const RosterUploadScreen({super.key});

  @override
  State<RosterUploadScreen> createState() => _RosterUploadScreenState();
}

class _RosterUploadScreenState extends State<RosterUploadScreen> {
  late final TextEditingController _labelController;
  String _line = _lines.first;
  bool _labelIsAutoSuggested = true;
  final List<PickedRosterFile> _files = [];
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _labelController = TextEditingController(text: _suggestedLabel(_line));
  }

  @override
  void dispose() {
    _labelController.dispose();
    super.dispose();
  }

  void _onLineChanged(String? line) {
    if (line == null) return;
    setState(() {
      _line = line;
      if (_labelIsAutoSuggested) {
        _labelController.text = _suggestedLabel(_line);
      }
    });
  }

  Future<void> _pickFiles() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'xlsx'],
      allowMultiple: true,
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;

    final picked = <PickedRosterFile>[];
    for (final file in result.files) {
      final bytes = file.bytes;
      final extension = file.extension?.toLowerCase();
      if (bytes == null || extension == null || !_contentTypesByExtension.containsKey(extension)) {
        continue;
      }
      picked.add(PickedRosterFile(
        bytes: bytes,
        fileName: file.name,
        contentType: _contentTypesByExtension[extension]!,
      ));
    }
    setState(() => _files.addAll(picked));
  }

  void _removeFile(int index) {
    setState(() => _files.removeAt(index));
  }

  Future<void> _save() async {
    if (_files.isEmpty || _labelController.text.trim().isEmpty) return;

    final auth = context.read<AuthProvider>();
    final roster = context.read<RosterProvider>();

    setState(() => _isSaving = true);
    final success = await roster.addRoster(
      label: _labelController.text.trim(),
      line: _line,
      files: _files,
      uploadedByUid: auth.appUser!.uid,
    );
    setState(() => _isSaving = false);

    if (success && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Grafik dodany')),
      );
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final roster = context.watch<RosterProvider>();

    return Scaffold(
      appBar: AppBar(title: const Text('Dodaj grafik')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Wybierz jedno lub więcej zdjęć stron grafiku (.jpg, .png) albo plik .xlsx. '
            'Wszystkie wybrane pliki utworzą jeden wpis, który maszyniści przeglądają '
            'strona po stronie.',
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            initialValue: _line,
            decoration: const InputDecoration(labelText: 'Linia'),
            items: _lines.map((l) => DropdownMenuItem(value: l, child: Text(l))).toList(),
            onChanged: _onLineChanged,
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _pickFiles,
            icon: const Icon(Icons.folder_open),
            label: Text(_files.isEmpty ? 'Wybierz pliki' : 'Dodaj kolejne pliki'),
          ),
          if (_files.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Wybrano ${_files.length} plik(ów):',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            ...List.generate(_files.length, (index) {
              final file = _files[index];
              return ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: file.contentType.startsWith('image/')
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Image.memory(file.bytes, width: 40, height: 40, fit: BoxFit.cover),
                      )
                    : const Icon(Icons.description),
                title: Text('${index + 1}. ${file.fileName}', overflow: TextOverflow.ellipsis),
                trailing: IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: 'Usuń',
                  onPressed: () => _removeFile(index),
                ),
              );
            }),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _labelController,
            decoration: const InputDecoration(
              labelText: 'Opis / nazwa grafiku',
              hintText: 'np. Grafik sierpień 2026 – M1',
            ),
            onChanged: (_) => _labelIsAutoSuggested = false,
          ),
          if (roster.errorMessage != null) ...[
            const SizedBox(height: 16),
            Text(roster.errorMessage!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: (_files.isEmpty || _isSaving) ? null : _save,
            icon: const Icon(Icons.cloud_upload),
            label: Text(_isSaving ? 'Wgrywanie...' : 'Dodaj grafik (${_files.length} plik(ów))'),
          ),
        ],
      ),
    );
  }
}
