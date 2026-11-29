import 'package:flutter/material.dart';

import '../models/capability.dart';
import '../models/machinist_authorization.dart';
import '../models/staff_position.dart';
import '../services/admin_service.dart';
import '../services/auth_service.dart';
import '../widgets/authorizations_editor.dart';

/// Skąd konto ma dane uprawnienie — od tego zależy, co pokazuje wiersz na
/// liście uprawnień i czy da się go przełączyć.
enum CapabilitySource {
  /// Wynika ze stanowiska (tabela kPositionCapabilities) — nie da się go
  /// odebrać pojedynczej osobie, zmienia się tylko razem ze stanowiskiem.
  position,

  /// Stanowisko go nie daje, ale konto jest administratorem aplikacji,
  /// a ten może wszystko.
  admin,

  /// Nadane tej osobie indywidualnie, ponad stanowisko.
  extra,

  /// Konto go nie ma.
  none,
}

class CapabilityRow {
  final Capability capability;
  final CapabilitySource source;

  const CapabilityRow(this.capability, this.source);

  bool get granted => source != CapabilitySource.none;

  /// Przełącznik „nadaj dodatkowo” ma sens tylko tam, gdzie nadanie
  /// cokolwiek zmienia: uprawnienia ze stanowiska nie da się odebrać, a
  /// administrator i tak ma wszystkie.
  bool get editable =>
      source == CapabilitySource.extra || source == CapabilitySource.none;
}

/// Wiersze listy uprawnień w edycji konta — po jednym na każde
/// [Capability], w kolejności enuma.
///
/// Stanowisko ma pierwszeństwo przed administratorem: przy administratorze
/// wszystko jest „posiadane”, ale nadal widać, co zostałoby tej osobie po
/// odebraniu flagi. [extra] może zawierać uprawnienia, które daje też
/// stanowisko (np. po zmianie stanowiska w trakcie edycji) — pokazujemy je
/// wtedy jako „ze stanowiska”.
List<CapabilityRow> capabilityRows({
  required StaffPosition position,
  required bool isAdmin,
  required Set<Capability> extra,
}) {
  final fromPosition = kPositionCapabilities[position] ?? const <Capability>{};
  return [
    for (final c in Capability.values)
      CapabilityRow(
        c,
        fromPosition.contains(c)
            ? CapabilitySource.position
            : isAdmin
                ? CapabilitySource.admin
                : extra.contains(c)
                    ? CapabilitySource.extra
                    : CapabilitySource.none,
      ),
  ];
}

/// Administrator nie może odebrać flagi administratora SAMEMU SOBIE: gdyby
/// był jedynym, nikt nie mógłby już zarządzać kontami ani nadać jej z
/// powrotem (z aplikacji się nie da — trzeba by grzebać w konsoli Firebase).
/// Innemu administratorowi może — wtedy sam nim pozostaje, więc aplikacja
/// nie zostaje bez administratora.
bool isAdminSwitchLocked({
  required UserAccess original,
  required bool isOwnAccount,
}) =>
    isOwnAccount && original.isAdmin;

/// To, co faktycznie trafia do zapisu po edycji konta.
///
/// - Własnemu kontu flaga administratora nie spada, nawet gdyby ekran
///   podał `isAdmin: false` (patrz [isAdminSwitchLocked]) — blokada nie
///   może zależeć wyłącznie od wyszarzonego przełącznika.
/// - Z [extra] wypadają uprawnienia, które daje już stanowisko: zapisane
///   „dodatkowo” ma znaczyć dokładnie to, co administrator widział jako
///   włączony przełącznik. Inaczej nadanie ukryte pod „ze stanowiska”
///   wracałoby po cichu przy późniejszej zmianie stanowiska.
/// - Nadania indywidualne zostają także przy administratorze (ma wszystko,
///   więc nic nie zmieniają), żeby po odebraniu flagi osoba wróciła do
///   tego, co miała.
UserAccess resolveEditedAccess({
  required UserAccess original,
  required bool isOwnAccount,
  required StaffPosition position,
  required bool isAdmin,
  required Set<Capability> extra,
}) {
  final fromPosition = kPositionCapabilities[position] ?? const <Capability>{};
  return UserAccess(
    position: position,
    isAdmin: isAdmin ||
        isAdminSwitchLocked(original: original, isOwnAccount: isOwnAccount),
    extra: extra.difference(fromPosition),
  );
}

/// Lista wyboru stanowiska pogrupowana wg [StaffGroup] (nagłówki grup są
/// nieklikalne). Wspólna dla edycji konta i zakładania kont, żeby w obu
/// miejscach stanowiska były w tej samej kolejności i pod tymi samymi
/// nagłówkami.
class StaffPositionField extends StatelessWidget {
  final StaffPosition value;
  final ValueChanged<StaffPosition> onChanged;
  final String label;
  final String? helperText;

  const StaffPositionField({
    super.key,
    required this.value,
    required this.onChanged,
    this.label = 'Stanowisko',
    this.helperText,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final headerStyle = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.primary,
      fontWeight: FontWeight.w700,
    );

    final items = <DropdownMenuItem<StaffPosition>>[];
    // Zamknięta lista pokazuje samą etykietę, bez wcięcia z rozwiniętej.
    final selected = <Widget>[];
    for (final group in StaffGroup.values) {
      items.add(
        DropdownMenuItem<StaffPosition>(
          enabled: false,
          child: Text(group.label, style: headerStyle),
        ),
      );
      selected.add(const SizedBox.shrink());
      for (final p in StaffPosition.values.where((p) => p.group == group)) {
        items.add(
          DropdownMenuItem<StaffPosition>(
            value: p,
            child: Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Text(p.label),
            ),
          ),
        );
        selected.add(Text(p.label, overflow: TextOverflow.ellipsis));
      }
    }

    return DropdownButtonFormField<StaffPosition>(
      decoration: InputDecoration(
        labelText: label,
        helperText: helperText,
        helperMaxLines: 3,
      ),
      isExpanded: true,
      initialValue: value,
      items: items,
      selectedItemBuilder: (_) => selected,
      onChanged: (p) {
        if (p != null) onChanged(p);
      },
    );
  }
}

/// Część edycji konta odpowiadająca za dostęp: stanowisko, flaga
/// administratora i lista uprawnień. Bez własnego stanu i bez Firebase —
/// stan trzyma ekran, a dzięki temu zachowanie (co jest zablokowane i
/// dlaczego) da się sprawdzić testem widżetu.
class AccessEditor extends StatelessWidget {
  final StaffPosition position;
  final bool isAdmin;
  final Set<Capability> extra;

  /// Patrz [isAdminSwitchLocked].
  final bool adminLocked;

  final ValueChanged<StaffPosition> onPositionChanged;
  final ValueChanged<bool> onAdminChanged;
  final void Function(Capability capability, bool granted) onExtraChanged;

  const AccessEditor({
    super.key,
    required this.position,
    required this.isAdmin,
    required this.extra,
    required this.adminLocked,
    required this.onPositionChanged,
    required this.onAdminChanged,
    required this.onExtraChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rows = capabilityRows(
      position: position,
      isAdmin: isAdmin,
      extra: extra,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StaffPositionField(
          value: position,
          onChanged: onPositionChanged,
          helperText:
              'Kim ta osoba jest w zakładzie. Stanowisko samo daje uprawnienia '
              'oznaczone niżej jako „ze stanowiska”.',
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          key: const ValueKey('admin-switch'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Administrator aplikacji'),
          subtitle: const Text(
            'To nie stanowisko, tylko techniczne uprawnienie do zarządzania '
            'aplikacją: konta i stanowiska, spis telefonów, pliki grafików, '
            'beacony, profile wzorcowe, ustawienia, reset sytuacji ruchowej. '
            'Administrator ma też wszystkie uprawnienia z listy poniżej — '
            'nadawaj tylko osobom, które utrzymują aplikację.',
          ),
          value: isAdmin,
          onChanged: adminLocked ? null : onAdminChanged,
        ),
        if (adminLocked)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.lock_outline,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'To Twoje konto — nie możesz sam sobie odebrać uprawnień '
                    'administratora. Gdybyś był jedynym administratorem, nikt '
                    'nie mógłby już zarządzać kontami. Może to zrobić inny '
                    'administrator.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 8),
        Text('Uprawnienia', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(
          isAdmin
              ? 'Administrator aplikacji ma wszystkie uprawnienia. Nadania '
                  'indywidualne są zachowane i wrócą po wyłączeniu administratora.'
              : 'Uprawnienia ze stanowiska zmieniają się tylko razem ze '
                  'stanowiskiem. Pozostałe możesz nadać tej osobie dodatkowo.',
          style: theme.textTheme.bodySmall?.copyWith(color: Colors.grey),
        ),
        for (final row in rows) _buildRow(theme, row),
      ],
    );
  }

  Widget _buildRow(ThemeData theme, CapabilityRow row) {
    final c = row.capability;
    final note = switch (row.source) {
      CapabilitySource.position => 'ze stanowiska: ${position.label}',
      CapabilitySource.admin => 'ma jako administrator aplikacji',
      CapabilitySource.extra => 'nadane dodatkowo',
      CapabilitySource.none => 'nadaj dodatkowo',
    };
    final subtitle = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(c.description),
        const SizedBox(height: 2),
        Text(
          note,
          style: theme.textTheme.labelSmall?.copyWith(
            color: row.granted ? theme.colorScheme.primary : Colors.grey,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );

    if (row.editable) {
      return SwitchListTile(
        key: ValueKey('capability-${c.code}'),
        contentPadding: EdgeInsets.zero,
        title: Text(c.label),
        subtitle: subtitle,
        value: row.granted,
        onChanged: (v) => onExtraChanged(c, v),
      );
    }
    // Celowo nie wyszarzony przełącznik: wyłączony SwitchListTile szarzy też
    // tytuł, a to są uprawnienia, które konto MA — tylko nie stąd się je
    // odbiera.
    return ListTile(
      key: ValueKey('capability-${c.code}'),
      contentPadding: EdgeInsets.zero,
      title: Text(c.label),
      subtitle: subtitle,
      trailing: Padding(
        padding: const EdgeInsets.only(right: 12),
        child: Icon(
          Icons.check_circle,
          color: theme.colorScheme.primary,
          semanticLabel: 'posiadane',
        ),
      ),
    );
  }
}

class AdminUserEditScreen extends StatefulWidget {
  final AppUser user;

  const AdminUserEditScreen({super.key, required this.user});

  @override
  State<AdminUserEditScreen> createState() => _AdminUserEditScreenState();
}

class _AdminUserEditScreenState extends State<AdminUserEditScreen> {
  final _adminService = AdminService();
  final _authService = AuthService();
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _firstNameController;
  late final TextEditingController _lastNameController;
  late final TextEditingController _serviceNumberController;
  late final TextEditingController _licenseNumberController;
  late final TextEditingController _phoneNumberController;
  late StaffPosition _position;
  late bool _isAdmin;
  // Podczas edycji trzymamy nadania niezależnie od stanowiska (przełączenie
  // stanowiska tam i z powrotem nie może ich zgubić) — do zapisu porządkuje
  // je resolveEditedAccess.
  late Set<Capability> _extra;
  late bool _approved;
  late List<MachinistAuthorization> _authorizations;
  bool _isSaving = false;
  bool _isDeleting = false;
  String? _errorMessage;

  bool get _isOwnAccount => _authService.currentUser?.uid == widget.user.uid;

  @override
  void initState() {
    super.initState();
    _firstNameController = TextEditingController(text: widget.user.firstName);
    _lastNameController = TextEditingController(text: widget.user.lastName);
    _serviceNumberController = TextEditingController(text: widget.user.serviceNumber);
    _licenseNumberController = TextEditingController(text: widget.user.licenseNumber);
    _phoneNumberController = TextEditingController(text: widget.user.phoneNumber);
    _position = widget.user.position;
    _isAdmin = widget.user.isAdmin;
    _extra = {...widget.user.access.extra};
    _approved = widget.user.approved;
    _authorizations = List.of(widget.user.authorizations);
  }

  @override
  void dispose() {
    _firstNameController.dispose();
    _lastNameController.dispose();
    _serviceNumberController.dispose();
    _licenseNumberController.dispose();
    _phoneNumberController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });
    try {
      await _adminService.updateUser(
        widget.user.uid,
        access: resolveEditedAccess(
          original: widget.user.access,
          isOwnAccount: _isOwnAccount,
          position: _position,
          isAdmin: _isAdmin,
          extra: _extra,
        ),
        firstName: _firstNameController.text.trim(),
        lastName: _lastNameController.text.trim(),
        serviceNumber: _serviceNumberController.text.trim(),
        licenseNumber: _licenseNumberController.text.trim(),
        phoneNumber: _phoneNumberController.text.trim(),
        approved: _approved,
      );
      await _adminService.updateAuthorizations(widget.user.uid, _authorizations);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Konto zaktualizowane')),
        );
        Navigator.pop(context, true);
      }
    } on ServiceNumberTakenException catch (e) {
      setState(() => _errorMessage = e.toString());
    } catch (e) {
      setState(() => _errorMessage = 'Nie udało się zapisać zmian');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Usunąć konto?'),
        content: Text(
          'Konto ${widget.user.hasProfileData ? widget.user.displayName : widget.user.email} '
          'zostanie trwale usunięte z aplikacji — utraci dostęp i wszystkie dane profilu '
          '(imię, numer służbowy, numer maszynisty, telefon). Tej operacji nie można cofnąć.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Usuń'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() {
      _isDeleting = true;
      _errorMessage = null;
    });
    try {
      await _adminService.deleteUser(widget.user);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Konto usunięte')),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      setState(() => _errorMessage = 'Nie udało się usunąć konta');
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.user.email)),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            AccessEditor(
              position: _position,
              isAdmin: _isAdmin,
              extra: _extra,
              adminLocked: isAdminSwitchLocked(
                original: widget.user.access,
                isOwnAccount: _isOwnAccount,
              ),
              onPositionChanged: (p) => setState(() => _position = p),
              onAdminChanged: (v) => setState(() => _isAdmin = v),
              onExtraChanged: (c, granted) => setState(() {
                if (granted) {
                  _extra.add(c);
                } else {
                  _extra.remove(c);
                }
              }),
            ),
            const Divider(height: 32),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Konto zatwierdzone'),
              // Własnego konta nie da się tu zablokować z tego samego powodu,
              // dla którego nie da się sobie odebrać administratora:
              // niezatwierdzony administrator ląduje na ekranie oczekiwania
              // i nie ma już jak wejść do panelu, żeby to cofnąć. Reguły
              // Firestore odrzucają taki zapis także spoza aplikacji.
              subtitle: Text(
                _isOwnAccount
                    ? 'Własnego konta nie można zablokować — nie dałoby się tego cofnąć z aplikacji'
                    : 'Wyłącz, by ponownie zablokować dostęp do aplikacji',
              ),
              value: _approved,
              onChanged: _isOwnAccount ? null : (v) => setState(() => _approved = v),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _firstNameController,
              decoration: const InputDecoration(labelText: 'Imię'),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Podaj imię' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _lastNameController,
              decoration: const InputDecoration(labelText: 'Nazwisko'),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Podaj nazwisko' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _serviceNumberController,
              decoration: const InputDecoration(labelText: 'Numer służbowy', counterText: ''),
              keyboardType: TextInputType.number,
              maxLength: 4,
              validator: (v) =>
                  (v == null || v.isEmpty || RegExp(r'^\d{4}$').hasMatch(v)) ? null : 'Musi mieć 4 cyfry',
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _licenseNumberController,
              decoration:
                  const InputDecoration(labelText: 'Numer prawa kierowania', counterText: ''),
              keyboardType: TextInputType.number,
              maxLength: 3,
              validator: (v) =>
                  (v == null || v.isEmpty || RegExp(r'^\d{3}$').hasMatch(v)) ? null : 'Musi mieć 3 cyfry',
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _phoneNumberController,
              decoration: const InputDecoration(labelText: 'Numer telefonu', counterText: ''),
              keyboardType: TextInputType.phone,
              maxLength: 9,
              validator: (v) =>
                  (v == null || v.isEmpty || RegExp(r'^\d{9}$').hasMatch(v)) ? null : 'Podaj 9-cyfrowy numer',
            ),
            const SizedBox(height: 24),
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
            const SizedBox(height: 32),
            const Divider(),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              onPressed: (_isDeleting || _isOwnAccount) ? null : _confirmDelete,
              icon: const Icon(Icons.delete_forever),
              label: Text(_isDeleting ? 'Usuwanie...' : 'Usuń konto'),
            ),
            if (_isOwnAccount) ...[
              const SizedBox(height: 8),
              const Text(
                'Nie możesz usunąć własnego konta',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
