enum UserRole { maszynista, starszyMaszynista, instruktor, administrator }

extension UserRoleCode on UserRole {
  String get code {
    switch (this) {
      case UserRole.maszynista:
        return 'maszynista';
      case UserRole.starszyMaszynista:
        return 'starszy_maszynista';
      case UserRole.instruktor:
        return 'instruktor';
      case UserRole.administrator:
        return 'administrator';
    }
  }

  String get label {
    switch (this) {
      case UserRole.maszynista:
        return 'Maszynista';
      case UserRole.starszyMaszynista:
        return 'Starszy Maszynista';
      case UserRole.instruktor:
        return 'Instruktor';
      case UserRole.administrator:
        return 'Administrator';
    }
  }

  static UserRole fromCode(String? code) {
    return UserRole.values.firstWhere((r) => r.code == code, orElse: () => UserRole.maszynista);
  }
}
