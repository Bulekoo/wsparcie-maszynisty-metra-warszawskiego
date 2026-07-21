/// Wspólna polityka haseł — używana zarówno przy rejestracji/zmianie hasła
/// przez użytkownika, jak i przy generowaniu haseł tymczasowych przez
/// administratora (patrz AccountProvisioningService), żeby oba miejsca
/// zawsze były zgodne.
class PasswordPolicy {
  static const minLength = 8;
  static final _upperPattern = RegExp('[A-ZĄĆĘŁŃÓŚŹŻ]');
  static final _specialPattern = RegExp(r'''[!@#$%^&*()\-_=+\[\]{}|;:,.<>?/~`]''');

  static const helperText = 'Min. 8 znaków, w tym 1 wielka litera i 1 znak specjalny';

  /// Zwraca komunikat błędu, jeśli hasło nie spełnia polityki, albo null gdy jest ok.
  static String? validate(String password) {
    if (password.length < minLength) return 'Hasło musi mieć min. $minLength znaków';
    if (!_upperPattern.hasMatch(password)) return 'Hasło musi zawierać wielką literę';
    if (!_specialPattern.hasMatch(password)) return 'Hasło musi zawierać znak specjalny';
    return null;
  }

  static bool isValid(String password) => validate(password) == null;
}
