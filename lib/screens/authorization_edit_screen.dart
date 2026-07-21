import 'package:flutter/material.dart';

import '../models/machinist_authorization.dart';
import '../services/admin_service.dart';
import '../services/auth_service.dart';
import '../widgets/authorizations_editor.dart';

/// Węższy ekran niż pełna edycja konta administratora — pozwala
/// instruktorowi (i administratorowi) zarządzać wyłącznie autoryzacjami
/// danej osoby. Reguły Firestore egzekwują to niezależnie: instruktor może
/// zapisać tylko pole `authorizations`, nie resztę profilu.
class AuthorizationEditScreen extends StatefulWidget {
  final AppUser user;

  const AuthorizationEditScreen({super.key, required this.user});

  @override
  State<AuthorizationEditScreen> createState() => _AuthorizationEditScreenState();
}

class _AuthorizationEditScreenState extends State<AuthorizationEditScreen> {
  final _adminService = AdminService();
  late List<MachinistAuthorization> _authorizations;
  bool _isSaving = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _authorizations = List.of(widget.user.authorizations);
  }

  Future<void> _save() async {
    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });
    try {
      await _adminService.updateAuthorizations(widget.user.uid, _authorizations);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Zapisano autoryzacje')),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      setState(() => _errorMessage = 'Nie udało się zapisać zmian');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.user.displayName)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Nr ew. ${widget.user.serviceNumber}',
            style: const TextStyle(color: Colors.grey),
          ),
          const SizedBox(height: 16),
          AuthorizationsEditor(
            userUid: widget.user.uid,
            authorizations: _authorizations,
            onChanged: (list) => setState(() => _authorizations = list),
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _isSaving ? null : _save,
            icon: const Icon(Icons.save),
            label: Text(_isSaving ? 'Zapisywanie...' : 'Zapisz'),
          ),
          if (_errorMessage != null) ...[
            const SizedBox(height: 16),
            Text(
              _errorMessage!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }
}
