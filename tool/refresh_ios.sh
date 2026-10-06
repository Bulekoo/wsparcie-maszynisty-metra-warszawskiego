#!/bin/bash
# Odświeża instalację na iPhonie po wygaśnięciu 7-dniowego profilu
# provisioning darmowego Apple ID.
#
# Dlaczego w ogóle trzeba to robić: darmowe konto Apple dostaje profil ważny
# 7 dni (sam certyfikat jest ważny rok — patrz `Apple Development:` w
# embedded.mobileprovision). Po tygodniu aplikacja przestaje się uruchamiać,
# choć nic w niej się nie zmieniło. Jedyne trwałe wyjście to płatny Apple
# Developer Program; do tego czasu wystarczy przebudować i wgrać na nowo.
#
# Użycie:
#   tool/refresh_ios.sh            # zbuduj z najnowszego origin/main i wgraj
#   tool/refresh_ios.sh --no-pull  # zbuduj to, co jest w klonie
#
# Wymaga: odblokowanego iPhone'a w tej samej sieci (na zablokowanym nie da
# się zamontować obrazu deweloperskiego) oraz zalogowanego Apple ID w Xcode.
# Po instalacji iOS i tak każe ręcznie zaufać profilowi w Ustawieniach —
# zdalne uruchomienie na końcu skryptu zwykle pada z tego powodu i to jest
# normalne; wystarczy zaufać i dotknąć ikony.
set -euo pipefail

CLONE="${IOS_BUILD_CLONE:-$HOME/Developer/wsparcie-maszynisty-ios-build}"
BUNDLE_ID="com.wsparciemaszynisty.maszynistaMetra"

log() { printf '\n=== %s ===\n' "$1"; }

[ -d "$CLONE" ] || { echo "Brak klonu do budowania iOS: $CLONE" >&2; exit 1; }

if [ "${1:-}" != "--no-pull" ]; then
  log "Aktualizacja kodu"
  git -C "$CLONE" fetch --quiet
  # --ff-only celowo: ten klon ma byc wyłącznie kopią origin/main do budowania,
  # nigdy miejscem pracy, więc rozjazd ma zatrzymać skrypt, a nie go scalać.
  git -C "$CLONE" merge origin/main --ff-only
fi
git -C "$CLONE" log --oneline -1

log "Szukanie iPhone'a"
# Wyciągamy UUID wzorcem, a nie pozycją kolumny: kolumna z modelem zawiera
# spacje ("iPhone 15 Pro (iPhone16,1)"), więc numer pola się rozjeżdża i
# skrypt brał nazwę urządzenia zamiast identyfikatora.
DEVICE_ID="$(xcrun devicectl list devices 2>/dev/null \
  | grep -E 'iPhone' | grep -E 'available|connected' \
  | grep -oE '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}' \
  | head -1)"
[ -n "$DEVICE_ID" ] || {
  echo "Nie znaleziono iPhone'a. Sprawdź, czy jest w tej samej sieci i sparowany." >&2
  exit 1
}
echo "$DEVICE_ID"

log "Budowanie (release)"
( cd "$CLONE" && flutter build ios --release )

APP="$CLONE/build/ios/iphoneos/Runner.app"

log "Instalacja"
# Zablokowany telefon zwraca kAMDMobileImageMounterDeviceLocked — to najczęstszy
# powód niepowodzenia, więc mówimy wprost, co zrobić, zamiast pokazywać surowy błąd.
if ! xcrun devicectl device install app --device "$DEVICE_ID" "$APP"; then
  echo "Instalacja nieudana — czy telefon jest ODBLOKOWANY? Odblokuj i uruchom skrypt ponownie." >&2
  exit 1
fi

log "Uruchamianie"
if ! xcrun devicectl device process launch --device "$DEVICE_ID" "$BUNDLE_ID"; then
  echo "" >&2
  echo "Zainstalowano, ale nie udało się uruchomić zdalnie. Dwie typowe przyczyny:" >&2
  echo "  - 'Locked' -> telefon zdążył się zablokować. Odblokuj i po prostu dotknij ikony;" >&2
  echo "    instalacja już jest zrobiona, nic nie trzeba powtarzać." >&2
  echo "  - 'not been explicitly trusted' -> Ustawienia > Ogólne > VPN i zarządzanie" >&2
  echo "    urządzeniem > profil dewelopera > Zaufaj, potem dotknij ikony. iOS prosi" >&2
  echo "    o to po KAŻDEJ reinstalacji po wygaśnięciu profilu (sprawdzone trzy" >&2
  echo "    tygodnie z rzędu z tym samym certyfikatem), nie tylko po jego zmianie." >&2
  exit 1
fi

EXPIRY="$(security cms -D -i "$APP/embedded.mobileprovision" 2>/dev/null \
  | plutil -extract ExpirationDate raw -o - - 2>/dev/null || true)"
log "Gotowe"
[ -n "$EXPIRY" ] && echo "Profil ważny do: $EXPIRY"
