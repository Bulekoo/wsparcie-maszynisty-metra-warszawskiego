'use strict';

// Wspólne zaplecze testów reguł: wczytanie reguł, tabela uprawnień wycięta
// z firestore.rules, "wyrocznia" (co POWINNO być dozwolone) i katalog
// operacji. Celowo NIE nazywa się *.test.js — `node --test` uruchamia tylko
// pliki testów, a ten jest przez nie importowany.

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { deleteApp, initializeApp } = require('firebase/app');
const lite = require('firebase/firestore/lite');

const REPO_ROOT = path.resolve(__dirname, '..');

// ── Klient Firestore do testów ───────────────────────────────────────────
// Celowo NIE env.authenticatedContext(uid).firestore() z biblioteki: tamten
// klient (pełne SDK) czyta przez jeden długo żyjący strumień Listen. Gdy
// katalog operacji szedł na nim równolegle, emulator zrywał strumień
// ("INTERNAL: Failed to frame message" w firestore-debug.log), a SDK po
// 10 s zgłaszało "Failed to get document because the client is offline" —
// test padał, choć reguły były w porządku. Do tego biblioteka trzyma
// klienta każdego kontekstu aż do env.cleanup(), czyli przy ponad stu
// aktorach ponad stu żywych klientów naraz. SDK "lite" robi każdy odczyt i
// zapis osobnym żądaniem HTTP, bez strumieni, a klienta zamykamy zaraz po
// użyciu. Reguły ocenia ten sam silnik: getDoc to `get`, getDocs to `list`.
//
// Zwracany obiekt ma kształt API "compat" (db.doc(ścieżka).get() itd.),
// żeby katalog operacji czytał się jak kod aplikacji.
let clientCounter = 0;

function openClient(env, mockUserToken) {
  const { host, port } = env.emulators.firestore;
  const app = initializeApp({ projectId: env.projectId }, `rules-tests-${process.pid}-${clientCounter++}`);
  const db = lite.getFirestore(app);
  lite.connectFirestoreEmulator(db, host, port, mockUserToken === undefined ? undefined : { mockUserToken });

  const docApi = (docPath) => {
    const ref = lite.doc(db, docPath);
    return {
      ref,
      get: () => lite.getDoc(ref),
      set: (data) => lite.setDoc(ref, data),
      update: (data) => lite.updateDoc(ref, data),
      delete: () => lite.deleteDoc(ref),
    };
  };
  return {
    doc: docApi,
    collection: (name) => ({
      get: () => lite.getDocs(lite.collection(db, name)),
      where: (field, op, value) => ({
        get: () => lite.getDocs(lite.query(lite.collection(db, name), lite.where(field, op, value))),
      }),
    }),
    // Transakcja jak w aplikacji (SpecialOrderSyncService): odczyt stanu i
    // zapis w jednym zatwierdzeniu. `tx` przyjmuje obiekty z db.doc(ścieżka).
    runTransaction: (body) =>
      lite.runTransaction(db, (tx) =>
        body({
          get: (d) => tx.get(d.ref),
          set: (d, data) => tx.set(d.ref, data),
          update: (d, data) => tx.update(d.ref, data),
        }),
      ),
    // Wiele dokumentów jednym zapisem: { 'kolekcja/id': dane, ... }.
    setAll: async (docs) => {
      const batch = lite.writeBatch(db);
      for (const [docPath, data] of Object.entries(docs)) batch.set(lite.doc(db, docPath), data);
      await batch.commit();
    },
    close: () => deleteApp(app),
  };
}

async function withClient(env, mockUserToken, callback) {
  const client = openClient(env, mockUserToken);
  try {
    return await callback(client);
  } finally {
    await client.close();
  }
}

// Zalogowany użytkownik — token w tej samej postaci, w jakiej buduje go
// biblioteka w authenticatedContext().
function asUser(env, uid, callback) {
  return withClient(env, { sub: uid, user_id: uid }, callback);
}

function asAnonymous(env, callback) {
  return withClient(env, undefined, callback);
}

// Token "owner" emulator traktuje jako pominięcie reguł — tylko do
// zasiewania i sprawdzania stanu, jak withSecurityRulesDisabled.
function asOwner(env, callback) {
  return withClient(env, 'owner', callback);
}

function readRepoFile(relativePath) {
  return fs.readFileSync(path.join(REPO_ROOT, relativePath), 'utf8');
}

// Reguły sprzed stanowisk (commit 4ae3e4e), zamrożone bajt w bajt. Służą do
// testu różnicowego: konto z dawnym dokumentem (samo pole `role`) ma pod
// nowymi regułami dostać DOKŁADNIE te same odpowiedzi co pod tymi.
function readRulesBeforePositions() {
  return fs.readFileSync(path.join(__dirname, 'fixtures', 'firestore.before-positions.rules'), 'utf8');
}

// Tabela "stanowisko -> uprawnienia" wycięta z bloku między znacznikami w
// firestore.rules. Testy NIE mają własnej kopii tabeli: zgodność bloku z
// Dartem pilnuje test/position_capabilities_rules_test.dart, a tu sprawdzamy
// resztę łańcucha — że reguły faktycznie stosują ten blok (rozpoznanie
// stanowiska, can(), przypisanie kolekcja -> uprawnienie).
function parsePositionCapabilities(rulesText) {
  const block = /\/\/ BEGIN position-capabilities[^\n]*\n([\s\S]*?)\/\/ END position-capabilities/.exec(rulesText);
  assert.ok(block, 'firestore.rules nie zawiera bloku position-capabilities');
  const literal = /return\s*(\{[\s\S]*\})\s*;/.exec(block[1]);
  assert.ok(literal, 'blok position-capabilities nie zawiera "return { ... };"');
  return JSON.parse(literal[1].replace(/'/g, '"'));
}

const CAPABILITIES = [
  'drive',
  'edit_duty_roster',
  'edit_monthly_schedule',
  'use_break_planner',
  'manage_traffic',
  'review_reports',
  'manage_authorizations',
  'manage_rolling_stock',
  'issue_special_orders',
  'experimental',
];

// Dokument użytkownika w kształcie zapisywanym przez aplikację po zmianie
// (UserAccess.toUserData): nowe pola PLUS dawne `role` /
// `canUseBreakPlanner` / `isBetaTester` dla starszych wersji. Ważne w
// testach, bo dawne `role` bywa wtedy "za wysokie" (Mistrz Grafików ma
// role == 'instruktor') — reguły muszą patrzeć na `position`, nie na `role`.
const INSTRUKTOR_LEVEL = [
  'kierownik',
  'zastepca_kierownika',
  'mistrz_placht',
  'mistrz_grafikow',
  'inspektor',
  'instruktor',
];

function legacyRoleFor(position, isAdmin) {
  if (isAdmin) return 'administrator';
  if (INSTRUKTOR_LEVEL.includes(position)) return 'instruktor';
  if (position === 'starszy_maszynista') return 'starszy_maszynista';
  return 'maszynista';
}

function userDocAsWrittenByApp({ position, isAdmin = false, extra = [], approved = true }) {
  return {
    firstName: 'Jan',
    lastName: 'Testowy',
    approved,
    position,
    isAdmin,
    extraCapabilities: [...extra].sort(),
    role: legacyRoleFor(position, isAdmin),
    canUseBreakPlanner: extra.includes('use_break_planner'),
    isBetaTester: extra.includes('experimental'),
  };
}

// Wyrocznia: kim jest aktor i co mu wolno — to samo, co UserAccess w Darcie
// (lib/models/capability.dart) i funkcje pomocnicze w firestore.rules,
// zapisane trzeci raz, niezależnie, żeby test porównywał reguły z
// założeniem, a nie z samymi sobą.
function accessOf(actor, table) {
  const nothing = { signedIn: false, approved: false, isAdmin: false, can: () => false };
  if (actor.auth === false) return nothing;
  const doc = actor.doc;
  // Zalogowany bez dokumentu w /users: reguły nie mają skąd wziąć ani
  // zatwierdzenia, ani uprawnień.
  if (doc == null) return { ...nothing, signedIn: true };

  const isAdmin = doc.isAdmin === true || doc.role === 'administrator';
  const known = (code) => typeof code === 'string' && Object.hasOwn(table, code);
  const position = known(doc.position) ? doc.position : known(doc.role) ? doc.role : 'maszynista';
  const caps = new Set(table[position]);
  if (Array.isArray(doc.extraCapabilities)) {
    for (const code of doc.extraCapabilities) caps.add(code);
  }
  if (doc.canUseBreakPlanner === true) caps.add('use_break_planner');
  if (doc.isBetaTester === true) caps.add('experimental');
  // Konto bez pola `approved` (sprzed jego wprowadzenia) jest zatwierdzone.
  const approved = !Object.hasOwn(doc, 'approved') || doc.approved === true;
  // Konto niezatwierdzone (zablokowane) nie ma na serwerze NIC: ani flagi
  // administratora, ani uprawnień ze stanowiska.
  return {
    signedIn: true,
    approved,
    isAdmin: approved && isAdmin,
    position,
    can: (cap) => approved && (isAdmin || caps.has(cap)),
  };
}

// ── Katalog operacji ─────────────────────────────────────────────────────
// Każda operacja: nazwa, warunek z wyroczni (`expect`), dokumenty do
// zasiania (`seed`) i samo wywołanie (`run`). Każda ma WŁASNE dokumenty
// (id z numeru operacji i klucza aktora), więc udany zapis jednej nie
// zmienia wyniku innej, a wynik nie zależy od kolejności wykonania.
//
// `public: true` — jedyne operacje dozwolone bez logowania.

const SOMEONE_ELSE = 'ktos_inny';

function buildCatalog() {
  const ops = [];
  const add = (name, expect, def) => {
    assert.ok(!ops.some((o) => o.name === name), `zdublowana nazwa operacji: ${name}`);
    ops.push({ id: `o${ops.length}`, name, expect, seed: () => ({}), public: false, ...def });
  };

  const getDoc = (coll) => (db, c) => db.doc(`${coll}/${c.id}`).get();
  const listAll = (coll) => (db) => db.collection(coll).get();
  const setDoc = (coll, data) => (db, c) => db.doc(`${coll}/${c.id}`).set(data(c));
  const updateDoc = (coll, data) => (db, c) => db.doc(`${coll}/${c.id}`).update(data(c));
  const deleteDoc = (coll) => (db, c) => db.doc(`${coll}/${c.id}`).delete();
  const seedDoc = (coll, data) => (c) => ({ [`${coll}/${c.id}`]: data(c) });

  // Kolekcja "czyta każdy zatwierdzony, pisze `writer`".
  const sharedCollection = (coll, writerLabel, writer) => {
    const existing = seedDoc(coll, () => ({ note: 'istniejący' }));
    add(`${coll}: odczyt dokumentu`, (a) => a.approved, { seed: existing, run: getDoc(coll) });
    add(`${coll}: lista`, (a) => a.approved, { run: listAll(coll) });
    add(`${coll}: utworzenie [${writerLabel}]`, writer, { run: setDoc(coll, () => ({ note: 'nowy' })) });
    add(`${coll}: zmiana [${writerLabel}]`, writer, {
      seed: existing,
      run: updateDoc(coll, () => ({ note: 'zmieniony' })),
    });
    add(`${coll}: usunięcie [${writerLabel}]`, writer, { seed: existing, run: deleteDoc(coll) });
  };

  const admin = (a) => a.isAdmin;
  const can = (cap) => (a) => a.can(cap);

  // ── users ──
  const otherUser = seedDoc('users', () => ({ role: 'maszynista', firstName: 'Inny', phoneNumber: '100' }));
  add('users: odczyt własnego konta', () => true, { run: (db, c) => db.doc(`users/${c.uid}`).get() });
  add('users: odczyt cudzego konta [admin]', admin, { seed: otherUser, run: getDoc('users') });
  add(
    'users: lista kont [manage_authorizations lub edit_duty_roster]',
    (a) => a.can('manage_authorizations') || a.can('edit_duty_roster'),
    { run: listAll('users') },
  );
  add('users: założenie konta [admin]', admin, {
    run: setDoc('users', () => ({ role: 'maszynista', firstName: 'Nowy' })),
  });
  add('users: nadanie autoryzacji cudzemu kontu [manage_authorizations]', can('manage_authorizations'), {
    seed: otherUser,
    run: updateDoc('users', () => ({ authorizations: { M1: '2026-01-01' } })),
  });
  add('users: zmiana telefonu cudzego konta [admin]', admin, {
    seed: otherUser,
    run: updateDoc('users', () => ({ phoneNumber: '999' })),
  });
  add('users: zmiana stanowiska cudzego konta [admin]', admin, {
    seed: otherUser,
    run: updateDoc('users', () => ({ position: 'kierownik' })),
  });
  add('users: nadanie flagi isAdmin cudzemu kontu [admin]', admin, {
    seed: otherUser,
    run: updateDoc('users', () => ({ isAdmin: true })),
  });
  add('users: nadanie extraCapabilities cudzemu kontu [admin]', admin, {
    seed: otherUser,
    run: updateDoc('users', () => ({ extraCapabilities: ['edit_duty_roster'] })),
  });
  add('users: autoryzacje + stanowisko cudzego konta naraz [admin]', admin, {
    seed: otherUser,
    run: updateDoc('users', () => ({ authorizations: { M1: '2026-01-01' }, position: 'kierownik' })),
  });
  add('users: zatwierdzenie cudzego konta [admin]', admin, {
    seed: seedDoc('users', () => ({ role: 'maszynista', approved: false })),
    run: updateDoc('users', () => ({ approved: true })),
  });
  add('users: usunięcie cudzego konta [admin]', admin, { seed: otherUser, run: deleteDoc('users') });

  // ── login_lookup ──
  const lookupOf = (uid) => seedDoc('login_lookup', (c) => ({ uid: uid(c), email: 'a@example.com' }));
  add('login_lookup: odczyt wpisu po numerze [każdy, bez logowania]', () => true, {
    public: true,
    seed: lookupOf(() => SOMEONE_ELSE),
    run: getDoc('login_lookup'),
  });
  add('login_lookup: lista [nikt]', () => false, { run: listAll('login_lookup') });
  add('login_lookup: utworzenie [admin]', admin, {
    run: setDoc('login_lookup', (c) => ({ uid: c.uid, email: 'n@example.com' })),
  });
  add('login_lookup: zmiana własnego wpisu', () => true, {
    seed: lookupOf((c) => c.uid),
    run: updateDoc('login_lookup', () => ({ email: 'b@example.com' })),
  });
  add('login_lookup: zmiana cudzego wpisu [admin]', admin, {
    seed: lookupOf(() => SOMEONE_ELSE),
    run: updateDoc('login_lookup', () => ({ email: 'b@example.com' })),
  });
  add('login_lookup: usunięcie [admin]', admin, { seed: lookupOf((c) => c.uid), run: deleteDoc('login_lookup') });

  // ── zarządzanie aplikacją: pisze wyłącznie administrator ──
  for (const coll of ['directory', 'rosters', 'beacon_registry', 'line_reference_profiles', 'settings']) {
    sharedCollection(coll, 'admin', admin);
  }

  // ── kolekcje pisane przez uprawnienie ──
  sharedCollection('train_order_swaps', 'manage_traffic', can('manage_traffic'));
  sharedCollection('crew_rosters', 'edit_duty_roster', can('edit_duty_roster'));
  sharedCollection('relief_rosters', 'edit_duty_roster', can('edit_duty_roster'));
  sharedCollection('monthly_schedules', 'edit_monthly_schedule', can('edit_monthly_schedule'));

  // ── shifts ──
  const shiftOf = (uid) => seedDoc('shifts', (c) => ({ uid: uid(c), line: 'M1', status: 'active' }));
  const ownShift = shiftOf((c) => c.uid);
  const othersShift = shiftOf(() => SOMEONE_ELSE);
  const readsAllShifts = (a) =>
    a.can('review_reports') || a.can('use_break_planner') || a.can('issue_special_orders');
  add('shifts: odczyt własnej służby', () => true, { seed: ownShift, run: getDoc('shifts') });
  add('shifts: odczyt cudzej służby [review_reports, use_break_planner lub issue_special_orders]', readsAllShifts, {
    seed: othersShift,
    run: getDoc('shifts'),
  });
  add('shifts: lista wszystkich służb [review_reports, use_break_planner lub issue_special_orders]', readsAllShifts, {
    run: listAll('shifts'),
  });
  add('shifts: lista własnych służb', () => true, {
    run: (db, c) => db.collection('shifts').where('uid', '==', c.uid).get(),
  });
  add('shifts: rozpoczęcie własnej służby', (a) => a.approved, {
    run: setDoc('shifts', (c) => ({ uid: c.uid, line: 'M1', status: 'active' })),
  });
  add('shifts: rozpoczęcie służby z jazdą jako maszynista [drive]', (a) => a.approved && a.can('drive'), {
    run: setDoc('shifts', (c) => ({ uid: c.uid, line: 'M1', status: 'active', role: 'maszynista' })),
  });
  add(
    'shifts: rozpoczęcie służby z jazdą jako starszy maszynista [drive]',
    (a) => a.approved && a.can('drive'),
    { run: setDoc('shifts', (c) => ({ uid: c.uid, line: 'M1', status: 'active', role: 'starszy_maszynista' })) },
  );
  add('shifts: rozpoczęcie służby bez jazdy (pełnienie funkcji)', (a) => a.approved, {
    run: setDoc('shifts', (c) => ({ uid: c.uid, line: 'M1', status: 'active', role: 'dyspozytor_metra' })),
  });
  add('shifts: rozpoczęcie służby na cudze konto [nikt]', () => false, {
    run: setDoc('shifts', () => ({ uid: SOMEONE_ELSE, line: 'M1', status: 'active' })),
  });
  add('shifts: zakończenie własnej służby', () => true, {
    seed: ownShift,
    run: updateDoc('shifts', () => ({ status: 'ended', endedAt: 1, postChecklistDone: 3 })),
  });
  add('shifts: podmiana linii we własnej służbie [nikt]', () => false, {
    seed: ownShift,
    run: updateDoc('shifts', () => ({ line: 'M2' })),
  });
  add('shifts: zmiana cudzej służby [nikt]', () => false, {
    seed: othersShift,
    run: updateDoc('shifts', () => ({ status: 'ended' })),
  });
  add('shifts: usunięcie własnej służby [nikt]', () => false, { seed: ownShift, run: deleteDoc('shifts') });

  // ── shift_motion_samples ──
  const samplesOf = (uid) => seedDoc('shift_motion_samples', (c) => ({ uid: uid(c), samples: [1] }));
  add('shift_motion_samples: odczyt własnych', () => true, {
    seed: samplesOf((c) => c.uid),
    run: getDoc('shift_motion_samples'),
  });
  add('shift_motion_samples: odczyt cudzych [review_reports]', can('review_reports'), {
    seed: samplesOf(() => SOMEONE_ELSE),
    run: getDoc('shift_motion_samples'),
  });
  add('shift_motion_samples: zapis własnych', (a) => a.approved, {
    run: setDoc('shift_motion_samples', (c) => ({ uid: c.uid, samples: [1, 2] })),
  });
  add('shift_motion_samples: zapis na cudze konto [nikt]', () => false, {
    run: setDoc('shift_motion_samples', () => ({ uid: SOMEONE_ELSE, samples: [1, 2] })),
  });
  add('shift_motion_samples: zmiana cudzych [nikt]', () => false, {
    seed: samplesOf(() => SOMEONE_ELSE),
    run: updateDoc('shift_motion_samples', () => ({ samples: [] })),
  });
  add('shift_motion_samples: usunięcie własnych [nikt]', () => false, {
    seed: samplesOf((c) => c.uid),
    run: deleteDoc('shift_motion_samples'),
  });

  // ── run_confirmations ──
  const confirmationOf = (uid) => seedDoc('run_confirmations', (c) => ({ reporterId: uid(c), stop: 'A1' }));
  add('run_confirmations: odczyt', (a) => a.approved, {
    seed: confirmationOf(() => SOMEONE_ELSE),
    run: getDoc('run_confirmations'),
  });
  add('run_confirmations: potwierdzenie we własnym imieniu', (a) => a.approved, {
    run: setDoc('run_confirmations', (c) => ({ reporterId: c.uid, stop: 'A1' })),
  });
  add('run_confirmations: potwierdzenie w cudzym imieniu [nikt]', () => false, {
    run: setDoc('run_confirmations', () => ({ reporterId: SOMEONE_ELSE, stop: 'A1' })),
  });
  add('run_confirmations: usunięcie (reset sytuacji ruchowej) [admin]', admin, {
    seed: confirmationOf((c) => c.uid),
    run: deleteDoc('run_confirmations'),
  });

  // ── motion_detection_events ──
  const eventOf = (uid) => seedDoc('motion_detection_events', (c) => ({ reporterId: uid(c), kind: 'ble' }));
  add('motion_detection_events: odczyt', (a) => a.approved, {
    seed: eventOf(() => SOMEONE_ELSE),
    run: getDoc('motion_detection_events'),
  });
  add('motion_detection_events: zgłoszenie we własnym imieniu', (a) => a.approved, {
    run: setDoc('motion_detection_events', (c) => ({ reporterId: c.uid, kind: 'ble' })),
  });
  add('motion_detection_events: oznaczenie korekty', (a) => a.approved, {
    seed: eventOf((c) => c.uid),
    run: updateDoc('motion_detection_events', () => ({ wasLaterCorrected: true, correctedAt: 1 })),
  });
  add('motion_detection_events: podmiana danych wykrycia [nikt]', () => false, {
    seed: eventOf((c) => c.uid),
    run: updateDoc('motion_detection_events', () => ({ kind: 'accelerometer' })),
  });
  add('motion_detection_events: usunięcie [admin]', admin, {
    seed: eventOf((c) => c.uid),
    run: deleteDoc('motion_detection_events'),
  });

  // ── incidents ──
  const incidentOf = (uid) => seedDoc('incidents', (c) => ({ reporterId: uid(c), text: 'usterka' }));
  const ownIncident = incidentOf((c) => c.uid);
  const othersIncident = incidentOf(() => SOMEONE_ELSE);
  add('incidents: odczyt', (a) => a.approved, { seed: othersIncident, run: getDoc('incidents') });
  add('incidents: lista', (a) => a.approved, { run: listAll('incidents') });
  add('incidents: zgłoszenie we własnym imieniu', (a) => a.approved, {
    run: setDoc('incidents', (c) => ({ reporterId: c.uid, text: 'usterka' })),
  });
  add('incidents: zgłoszenie w cudzym imieniu [nikt]', () => false, {
    run: setDoc('incidents', () => ({ reporterId: SOMEONE_ELSE, text: 'usterka' })),
  });
  add('incidents: zmiana własnego zgłoszenia', (a) => a.approved || a.can('review_reports'), {
    seed: ownIncident,
    run: updateDoc('incidents', () => ({ text: 'poprawione' })),
  });
  add('incidents: usunięcie własnego zgłoszenia', (a) => a.approved || a.can('review_reports'), {
    seed: ownIncident,
    run: deleteDoc('incidents'),
  });
  add('incidents: zmiana cudzego zgłoszenia [review_reports]', can('review_reports'), {
    seed: othersIncident,
    run: updateDoc('incidents', () => ({ text: 'poprawione' })),
  });
  add('incidents: usunięcie cudzego zgłoszenia [review_reports]', can('review_reports'), {
    seed: othersIncident,
    run: deleteDoc('incidents'),
  });

  // ── line_speed_restrictions ──
  const restriction = seedDoc('line_speed_restrictions', () => ({
    reportedByUid: SOMEONE_ELSE,
    status: 'pending',
    line: 'M1',
  }));
  const newRestriction = (status, uid) =>
    setDoc('line_speed_restrictions', (c) => ({ reportedByUid: uid(c), status, line: 'M1' }));
  add('line_speed_restrictions: odczyt', (a) => a.approved, {
    seed: restriction,
    run: getDoc('line_speed_restrictions'),
  });
  add(
    "line_speed_restrictions: zgłoszenie od razu 'confirmed' [manage_traffic]",
    (a) => a.approved && a.can('manage_traffic'),
    { run: newRestriction('confirmed', (c) => c.uid) },
  );
  add(
    "line_speed_restrictions: zgłoszenie 'pending' [tylko BEZ manage_traffic]",
    (a) => a.approved && !a.can('manage_traffic'),
    { run: newRestriction('pending', (c) => c.uid) },
  );
  add('line_speed_restrictions: zgłoszenie w cudzym imieniu [nikt]', () => false, {
    run: newRestriction('pending', () => SOMEONE_ELSE),
  });
  add('line_speed_restrictions: zgłoszenie z nieznanym statusem [nikt]', () => false, {
    run: newRestriction('ended', (c) => c.uid),
  });
  add('line_speed_restrictions: potwierdzenie/odwołanie [manage_traffic]', can('manage_traffic'), {
    seed: restriction,
    run: updateDoc('line_speed_restrictions', () => ({ status: 'confirmed' })),
  });
  add('line_speed_restrictions: usunięcie [admin]', admin, {
    seed: restriction,
    run: deleteDoc('line_speed_restrictions'),
  });

  // ── line_closures ──
  const closure = seedDoc('line_closures', () => ({ createdByUid: SOMEONE_ELSE, status: 'active', line: 'M1' }));
  const newClosure = (status, uid) =>
    setDoc('line_closures', (c) => ({ createdByUid: uid(c), status, line: 'M1' }));
  add('line_closures: odczyt', (a) => a.approved, { seed: closure, run: getDoc('line_closures') });
  add('line_closures: zamknięcie odcinka [manage_traffic]', (a) => a.approved && a.can('manage_traffic'), {
    run: newClosure('active', (c) => c.uid),
  });
  add('line_closures: zamknięcie w cudzym imieniu [nikt]', () => false, {
    run: newClosure('active', () => SOMEONE_ELSE),
  });
  add('line_closures: zamknięcie z nieznanym statusem [nikt]', () => false, {
    run: newClosure('ended', (c) => c.uid),
  });
  add('line_closures: zmiana/zakończenie [manage_traffic]', can('manage_traffic'), {
    seed: closure,
    run: updateDoc('line_closures', () => ({ status: 'ended' })),
  });
  add('line_closures: usunięcie [admin]', admin, { seed: closure, run: deleteDoc('line_closures') });

  // ── kolekcja, której reguły nie znają ──
  add('nieznana kolekcja: odczyt [nikt]', () => false, {
    seed: seedDoc('sekrety', () => ({ x: 1 })),
    run: getDoc('sekrety'),
  });
  add('nieznana kolekcja: zapis [nikt]', () => false, { run: setDoc('sekrety', () => ({ x: 1 })) });

  // ── special_orders ──
  const issues = can('issue_special_orders');
  const orderBody = (over) => ({
    kind: 'S',
    place: 'M1',
    number: '7',
    trainLabel: '5/23',
    orderDate: '2026-11-29',
    clauses: [{ templateId: 's1b', sectionTitle: '1. Zezwalam:', text: 'przejechać…' }],
    issuedByName: 'Dyspozytor',
    recipientName: 'Maszynista',
    status: 'issued',
    ...over,
  });
  const orderSeed = (over) => seedDoc('special_orders', (c) => orderBody(over(c)));
  const toMe = orderSeed((c) => ({ issuedByUid: SOMEONE_ELSE, recipientUid: c.uid }));
  const toOther = orderSeed(() => ({ issuedByUid: SOMEONE_ELSE, recipientUid: 'inny_maszynista' }));
  const byMe = orderSeed((c) => ({ issuedByUid: c.uid, recipientUid: 'inny_maszynista' }));
  const ackPatch = () => ({ status: 'acknowledged', acknowledgedByName: 'Ja', acknowledgedAt: 1 });
  const revokePatch = (c) => ({
    status: 'revoked',
    revokedByUid: c.uid,
    revokedByName: 'Ja',
    revokedAt: 1,
    revokeReason: 'pomyłka',
  });

  add('special_orders: odczyt rozkazu adresowanego do mnie', (a) => a.approved, {
    seed: toMe,
    run: getDoc('special_orders'),
  });
  add('special_orders: odczyt cudzego rozkazu [issue_special_orders]', issues, {
    seed: toOther,
    run: getDoc('special_orders'),
  });
  add('special_orders: lista moich rozkazów', (a) => a.approved, {
    run: (db, c) => db.collection('special_orders').where('recipientUid', '==', c.uid).get(),
  });
  add('special_orders: lista wszystkich z dnia [issue_special_orders]', issues, {
    run: (db) => db.collection('special_orders').where('orderDate', '==', '2026-11-29').get(),
  });
  add('special_orders: wydanie rozkazu [issue_special_orders]', issues, {
    run: setDoc('special_orders', (c) => orderBody({ issuedByUid: c.uid, recipientUid: 'inny_maszynista' })),
  });
  add('special_orders: wydanie rozkazu podpisanego cudzym uid [nikt]', () => false, {
    run: setDoc('special_orders', () => orderBody({ issuedByUid: SOMEONE_ELSE, recipientUid: 'inny_maszynista' })),
  });
  add('special_orders: wydanie rozkazu od razu „potwierdzonego" [nikt]', () => false, {
    run: setDoc('special_orders', (c) =>
      orderBody({ issuedByUid: c.uid, recipientUid: 'inny_maszynista', status: 'acknowledged', acknowledgedAt: 1 }),
    ),
  });
  add('special_orders: wydanie rozkazu bez adresata [nikt]', () => false, {
    run: setDoc('special_orders', (c) => orderBody({ issuedByUid: c.uid, recipientUid: '' })),
  });
  add('special_orders: potwierdzenie rozkazu adresowanego do mnie', (a) => a.approved, {
    seed: toMe,
    run: updateDoc('special_orders', ackPatch),
  });
  add('special_orders: potwierdzenie cudzego rozkazu [nikt]', () => false, {
    seed: toOther,
    run: updateDoc('special_orders', ackPatch),
  });
  add('special_orders: adresat zmienia treść przy potwierdzeniu [nikt]', () => false, {
    seed: toMe,
    run: updateDoc('special_orders', () => ({ ...ackPatch(), number: '8' })),
  });
  add('special_orders: adresat zmienia samą treść [nikt]', () => false, {
    seed: toMe,
    run: updateDoc('special_orders', () => ({ trainLabel: '9/99' })),
  });
  add('special_orders: ponowne potwierdzenie już potwierdzonego [nikt]', () => false, {
    seed: orderSeed((c) => ({ issuedByUid: SOMEONE_ELSE, recipientUid: c.uid, status: 'acknowledged', acknowledgedAt: 1 })),
    run: updateDoc('special_orders', () => ({ status: 'acknowledged', acknowledgedByName: 'Inny', acknowledgedAt: 2 })),
  });
  add('special_orders: potwierdzenie odwołanego [nikt]', () => false, {
    seed: orderSeed((c) => ({ issuedByUid: SOMEONE_ELSE, recipientUid: c.uid, status: 'revoked', revokedAt: 1 })),
    run: updateDoc('special_orders', ackPatch),
  });
  add('special_orders: odwołanie rozkazu [issue_special_orders]', issues, {
    seed: byMe,
    run: updateDoc('special_orders', revokePatch),
  });
  add('special_orders: odwołanie podpisane cudzym uid [nikt]', () => false, {
    seed: byMe,
    run: updateDoc('special_orders', (c) => ({ ...revokePatch(c), revokedByUid: SOMEONE_ELSE })),
  });
  add('special_orders: wydający dopisuje potwierdzenie za maszynistę [nikt]', () => false, {
    seed: byMe,
    run: updateDoc('special_orders', ackPatch),
  });
  add('special_orders: wydający zmienia treść wydanego rozkazu [nikt]', () => false, {
    seed: byMe,
    run: updateDoc('special_orders', () => ({ number: '8' })),
  });
  add('special_orders: usunięcie [admin]', admin, { seed: byMe, run: deleteDoc('special_orders') });

  return ops;
}

const CATALOG = buildCatalog();

async function outcomeOf(promise) {
  try {
    await promise;
    return 'allow';
  } catch (e) {
    // Tylko odmowa reguł jest wynikiem; każdy inny błąd (np. brak zasianego
    // dokumentu) to usterka samego testu i ma go wywrócić głośno.
    if (e && e.code === 'permission-denied') return 'deny';
    throw e;
  }
}

function uidOf(actor) {
  return `u_${actor.key}`;
}

// Zasiewa dokument aktora i dokumenty wszystkich operacji, po czym wykonuje
// cały katalog jako ten aktor. Zwraca Map: nazwa operacji -> 'allow'|'deny'.
async function runCatalog(env, actor) {
  const uid = uidOf(actor);
  const contextOf = (op) => ({ uid, id: `${op.id}_${actor.key}` });

  // Każdy aktor zaczyna od pustej bazy: listowanie kolekcji nie puchnie z
  // każdym kolejnym aktorem, a wynik jednego nie zależy od śmieci po
  // poprzednim. Testy idą pojedynczo (--test-concurrency=1), więc nikt
  // nikomu danych nie zabiera.
  await env.clearFirestore();

  const seed = {};
  if (actor.doc != null) seed[`users/${uid}`] = actor.doc;
  for (const op of CATALOG) Object.assign(seed, op.seed(contextOf(op)));
  await asOwner(env, (db) => db.setAll(seed));

  // Operacje po kolei, nie przez Promise.all — każda ma własne dokumenty,
  // ale kolejka daje powtarzalny log emulatora, gdy trzeba szukać, która
  // reguła odmówiła; czasowo to i tak ułamek sekundy na aktora.
  const run = async (db) => {
    const results = new Map();
    for (const op of CATALOG) {
      results.set(op.name, await outcomeOf(op.run(db, contextOf(op))));
    }
    return results;
  };
  return actor.auth === false ? asAnonymous(env, run) : asUser(env, uid, run);
}

function expectedOutcomes(actor, table) {
  const access = accessOf(actor, table);
  return new Map(
    CATALOG.map((op) => {
      const allowed = access.signedIn ? op.expect(access) : op.public;
      return [op.name, allowed ? 'allow' : 'deny'];
    }),
  );
}

// Lista różnic w czytelnej postaci — przy rozjeździe widać od razu wszystkie
// operacje, a nie tylko pierwszą.
function differences(actual, expected, actualLabel, expectedLabel) {
  const out = [];
  for (const [name, want] of expected) {
    const got = actual.get(name);
    if (got !== want) out.push(`${name}: ${actualLabel}=${got}, ${expectedLabel}=${want}`);
  }
  return out;
}

module.exports = {
  CAPABILITIES,
  CATALOG,
  SOMEONE_ELSE,
  accessOf,
  asAnonymous,
  asOwner,
  asUser,
  differences,
  expectedOutcomes,
  outcomeOf,
  parsePositionCapabilities,
  readRepoFile,
  readRulesBeforePositions,
  runCatalog,
  uidOf,
  userDocAsWrittenByApp,
};
