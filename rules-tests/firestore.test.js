'use strict';

// Testy firestore.rules na emulatorze — stanowiska i uprawnienia.
// Uruchamianie: patrz README.md (emulators:exec z projektem demo-*, żeby
// nic nie mogło dotknąć produkcji).

const { after, before, describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { assertFails, assertSucceeds, initializeTestEnvironment } = require('@firebase/rules-unit-testing');
const { setLogLevel } = require('firebase/firestore/lite');

// Każda odmowa reguł to w SDK ostrzeżenie na konsoli, a odmów jest tu z
// założenia kilka tysięcy — bez tego wynik testów ginie w szumie.
setLogLevel('error');

const {
  CAPABILITIES,
  CATALOG,
  accessOf,
  asOwner,
  asUser,
  differences,
  expectedOutcomes,
  parsePositionCapabilities,
  readRepoFile,
  readRulesBeforePositions,
  runCatalog,
  uidOf,
  userDocAsWrittenByApp,
} = require('./support');

const RULES = readRepoFile('firestore.rules');
const TABLE = parsePositionCapabilities(RULES);
const POSITIONS = Object.keys(TABLE);

// Dwa projekty w jednym emulatorze: bieżące reguły i reguły sprzed
// stanowisk (do testu różnicowego). Emulator trzyma reguły osobno dla
// każdego projektu.
let env;
let envBefore;

before(async () => {
  env = await initializeTestEnvironment({ projectId: 'demo-maszynista', firestore: { rules: RULES } });
  envBefore = await initializeTestEnvironment({
    projectId: 'demo-maszynista-przed',
    firestore: { rules: readRulesBeforePositions() },
  });
  await env.clearFirestore();
  await envBefore.clearFirestore();
});

after(async () => {
  await env?.cleanup();
  await envBefore?.cleanup();
});

// Cały katalog operacji jako dany aktor; reguły mają odpowiedzieć tak, jak
// wynika z wyroczni (tabela uprawnień + przypisanie operacja -> uprawnienie).
async function assertMatchesOracle(actor) {
  const actual = await runCatalog(env, actor);
  const diff = differences(actual, expectedOutcomes(actor, TABLE), 'reguły', 'oczekiwane');
  assert.deepEqual(diff, [], `${actor.key}: reguły rozjechały się z modelem uprawnień`);
  return actual;
}

async function seedUser(uid, doc) {
  await asOwner(env, (db) => db.doc(`users/${uid}`).set(doc));
}

// Stan dokumentu z pominięciem reguł; `undefined`, gdy dokumentu nie ma.
async function readUser(uid) {
  return asOwner(env, async (db) => (await db.doc(`users/${uid}`).get()).data());
}

describe('tabela uprawnień w regułach', () => {
  it('ma wiersz dla każdego z 12 stanowisk i zna tylko istniejące kody uprawnień', () => {
    assert.deepEqual(POSITIONS, [
      'kierownik',
      'zastepca_kierownika',
      'mistrz_placht',
      'mistrz_grafikow',
      'inspektor',
      'instruktor',
      'starszy_maszynista',
      'maszynista',
      'dyspozytor_metra',
      'dyspozytor_elektrowozowni',
      'mistrz_warsztatu',
      'warsztatowiec',
    ]);
    for (const [position, caps] of Object.entries(TABLE)) {
      for (const cap of caps) assert.ok(CAPABILITIES.includes(cap), `${position}: nieznane uprawnienie ${cap}`);
    }
  });
});

describe('(a) każde stanowisko: dostęp wtedy i tylko wtedy, gdy daje go tabela', () => {
  for (const position of POSITIONS) {
    it(`${position} — konto w kształcie zapisywanym przez aplikację`, async () => {
      await assertMatchesOracle({ key: `pos_${position}`, doc: userDocAsWrittenByApp({ position }) });
    });
  }

  for (const position of POSITIONS) {
    it(`${position} — konto z samym polem position`, async () => {
      await assertMatchesOracle({ key: `bare_${position}`, doc: { position } });
    });
  }

  it('nikt bez flagi administratora nie rusza zarządzania aplikacją — niezależnie od stanowiska', async () => {
    // Zapisane wprost, bez wyroczni: gdyby ktoś dopisał do tabeli coś, co
    // otwiera kolekcję administratora, ten test ma to pokazać palcem.
    const adminOnly = CATALOG.filter((op) => op.name.endsWith('[admin]')).map((op) => op.name);
    assert.ok(adminOnly.length >= 25, 'katalog zgubił operacje administratora');
    for (const position of POSITIONS) {
      const actual = await runCatalog(env, { key: `noadm_${position}`, doc: userDocAsWrittenByApp({ position }) });
      const allowed = adminOnly.filter((name) => actual.get(name) === 'allow');
      assert.deepEqual(allowed, [], `${position} wykonał operacje administratora`);
    }
  });

  it('stanowisko wygrywa z dawnym polem role: Mistrz Grafików (role "instruktor") nie edytuje płachty', async () => {
    const actual = await runCatalog(env, {
      key: 'grafiki_vs_role',
      doc: userDocAsWrittenByApp({ position: 'mistrz_grafikow' }),
    });
    assert.equal(actual.get('monthly_schedules: zmiana [edit_monthly_schedule]'), 'allow');
    assert.equal(actual.get('crew_rosters: zmiana [edit_duty_roster]'), 'deny');
    assert.equal(actual.get('relief_rosters: zmiana [edit_duty_roster]'), 'deny');
    assert.equal(actual.get('line_closures: zamknięcie odcinka [manage_traffic]'), 'deny');
    assert.equal(actual.get('users: lista kont [manage_authorizations lub edit_duty_roster]'), 'deny');
  });

  it('Mistrz Płacht edytuje płachtę i rezerwy, ale nie grafik miesięczny', async () => {
    const actual = await runCatalog(env, {
      key: 'plachty',
      doc: userDocAsWrittenByApp({ position: 'mistrz_placht' }),
    });
    assert.equal(actual.get('crew_rosters: zmiana [edit_duty_roster]'), 'allow');
    assert.equal(actual.get('relief_rosters: utworzenie [edit_duty_roster]'), 'allow');
    assert.equal(actual.get('monthly_schedules: zmiana [edit_monthly_schedule]'), 'deny');
  });

  it('Dyspozytor Metra zarządza ruchem, a jego zgłoszenie ograniczenia wchodzi od razu jako confirmed', async () => {
    const actual = await runCatalog(env, {
      key: 'dyspozytor',
      doc: userDocAsWrittenByApp({ position: 'dyspozytor_metra' }),
    });
    assert.equal(actual.get('train_order_swaps: utworzenie [manage_traffic]'), 'allow');
    assert.equal(actual.get('line_closures: zamknięcie odcinka [manage_traffic]'), 'allow');
    assert.equal(actual.get("line_speed_restrictions: zgłoszenie od razu 'confirmed' [manage_traffic]"), 'allow');
    assert.equal(actual.get("line_speed_restrictions: zgłoszenie 'pending' [tylko BEZ manage_traffic]"), 'deny');
    assert.equal(actual.get('crew_rosters: zmiana [edit_duty_roster]'), 'deny');
    assert.equal(actual.get('incidents: zmiana cudzego zgłoszenia [review_reports]'), 'deny');
  });
});

describe('administrator aplikacji (flaga isAdmin, niezależna od stanowiska)', () => {
  const admins = [
    { key: 'adm_app', doc: userDocAsWrittenByApp({ position: 'maszynista', isAdmin: true }) },
    // Sama flaga, bez dawnej roli "administrator" — dowód, że reguły
    // czytają `isAdmin`, a nie tylko `role`.
    { key: 'adm_flag_only', doc: { position: 'warsztatowiec', role: 'maszynista', isAdmin: true } },
    { key: 'adm_no_position', doc: { isAdmin: true } },
  ];
  for (const actor of admins) {
    it(`${actor.key}: może wszystko, co w ogóle jest dozwolone`, async () => {
      const actual = await assertMatchesOracle(actor);
      for (const op of CATALOG.filter((o) => o.name.endsWith('[admin]'))) {
        assert.equal(actual.get(op.name), 'allow', op.name);
      }
      assert.equal(actual.get('crew_rosters: zmiana [edit_duty_roster]'), 'allow');
      assert.equal(actual.get('monthly_schedules: zmiana [edit_monthly_schedule]'), 'allow');
    });
  }

  it('isAdmin musi być prawdziwym true — napis "true" ani 1 nie dają nic', async () => {
    for (const [key, value] of [
      ['adm_str', 'true'],
      ['adm_num', 1],
      ['adm_false', false],
      ['adm_null', null],
    ]) {
      const actual = await assertMatchesOracle({ key, doc: { position: 'maszynista', isAdmin: value } });
      assert.equal(actual.get('settings: zmiana [admin]'), 'deny', key);
    }
  });
});

// Porównanie „przed i po" ma sens tylko dla tego, co istniało przed zmianą:
// kolekcja rozkazów szczególnych doszła później, więc stare reguły
// odmawiają tam wszystkiego z definicji — to nie jest regresja.
const NEW_COLLECTIONS = ['special_orders:'];
function sinceBefore(outcomes) {
  return new Map([...outcomes].filter(([name]) => !NEW_COLLECTIONS.some((prefix) => name.startsWith(prefix))));
}

describe('(b) konta sprzed stanowisk (samo pole role) zachowują się dokładnie jak przed zmianą', () => {
  const legacyActors = [
    { key: 'old_maszynista', doc: { role: 'maszynista' } },
    { key: 'old_starszy', doc: { role: 'starszy_maszynista' } },
    { key: 'old_instruktor', doc: { role: 'instruktor' } },
    { key: 'old_admin', doc: { role: 'administrator' } },
    { key: 'old_maszynista_appr', doc: { role: 'maszynista', approved: true } },
    { key: 'old_instruktor_appr', doc: { role: 'instruktor', approved: true } },
    { key: 'old_maszynista_unappr', doc: { role: 'maszynista', approved: false } },
    { key: 'old_planner', doc: { role: 'maszynista', canUseBreakPlanner: true } },
    { key: 'old_planner_off', doc: { role: 'maszynista', canUseBreakPlanner: false } },
    { key: 'old_beta', doc: { role: 'starszy_maszynista', isBetaTester: true } },
    { key: 'old_instruktor_planner', doc: { role: 'instruktor', canUseBreakPlanner: true, isBetaTester: true } },
    { key: 'old_unknown_role', doc: { role: 'prezes' } },
    { key: 'old_no_doc', doc: null },
    { key: 'old_anon', doc: null, auth: false },
  ];

  for (const actor of legacyActors) {
    it(`${actor.key}: te same odpowiedzi pod regułami sprzed zmiany i po niej`, async () => {
      const now = await runCatalog(env, actor);
      const previously = await runCatalog(envBefore, actor);
      assert.deepEqual(differences(now, sinceBefore(previously), 'po zmianie', 'przed zmianą'), []);
      // I zgodnie z modelem — dawna rola czytana jak stanowisko.
      assert.deepEqual(differences(now, expectedOutcomes(actor, TABLE), 'reguły', 'oczekiwane'), []);
    });
  }

  for (const actor of [
    { key: 'old_instruktor_unappr', doc: { role: 'instruktor', approved: false } },
    { key: 'old_admin_unappr', doc: { role: 'administrator', approved: false } },
  ]) {
    it(`${actor.key}: zablokowane konto traci na serwerze to, co dawała mu rola (naprawiona luka)`, async () => {
      // Przed zmianą reguły pytały o samą rolę, więc konto zablokowane
      // przełącznikiem „Konto zatwierdzone" nadal mogło zapisywać płachty
      // czy zarządzać kontami — blokada działała tylko w aplikacji. Teraz
      // zablokowane konto odpowiada modelowi (nic poza własnym profilem), a
      // każda różnica względem starych reguł idzie wyłącznie w stronę odmowy.
      const now = await runCatalog(env, actor);
      const previously = await runCatalog(envBefore, actor);
      assert.deepEqual(differences(now, expectedOutcomes(actor, TABLE), 'reguły', 'oczekiwane'), []);
      const changed = differences(now, sinceBefore(previously), 'po zmianie', 'przed zmianą');
      assert.ok(changed.length > 0, 'stare reguły powinny były przepuszczać zablokowane konto');
      for (const line of changed) {
        assert.match(line, /po zmianie=deny, przed zmianą=allow$/, line);
      }
    });
  }

  it('konto bez pola role: jedyna różnica to naprawiony błąd — zgłasza ograniczenie jako pending', async () => {
    // Stare reguły czytały `.data.role` wprost, więc na dokumencie bez tego
    // pola `!isInstruktorOrAdmin()` rzucało błąd, a błąd w regule to odmowa:
    // takie konto nie mogło zgłosić ograniczenia prędkości w ogóle. Teraz
    // brak pola znaczy "maszynista" (jak positionFromUserData w Darcie).
    // Test pilnuje, że to JEDYNA różnica i że idzie w stronę "wolno to, co
    // zwykłemu maszyniście" — nic ponad to.
    const actor = { key: 'old_no_role', doc: { firstName: 'Bez', lastName: 'Roli' } };
    const now = await runCatalog(env, actor);
    const previously = await runCatalog(envBefore, actor);
    assert.deepEqual(differences(now, sinceBefore(previously), 'po zmianie', 'przed zmianą'), [
      "line_speed_restrictions: zgłoszenie 'pending' [tylko BEZ manage_traffic]: po zmianie=allow, przed zmianą=deny",
    ]);
    assert.deepEqual(differences(now, expectedOutcomes(actor, TABLE), 'reguły', 'oczekiwane'), []);
    // I dokładnie to samo, co dawny maszynista z wpisaną rolą.
    const maszynista = await runCatalog(env, { key: 'old_no_role_ref', doc: { role: 'maszynista' } });
    assert.deepEqual(differences(now, maszynista, 'bez roli', 'maszynista'), []);
  });

  it('dawny instruktor nadal robi wszystko, co dawało mu "instruktor lub administrator"', async () => {
    // Lista spisana ręcznie z reguł sprzed zmiany — niezależnie od tabeli.
    const actual = await runCatalog(env, { key: 'old_instruktor_pin', doc: { role: 'instruktor' } });
    for (const name of [
      'users: lista kont [manage_authorizations lub edit_duty_roster]',
      'users: nadanie autoryzacji cudzemu kontu [manage_authorizations]',
      'shifts: odczyt cudzej służby [review_reports, use_break_planner lub issue_special_orders]',
      'shifts: lista wszystkich służb [review_reports, use_break_planner lub issue_special_orders]',
      'shift_motion_samples: odczyt cudzych [review_reports]',
      'train_order_swaps: utworzenie [manage_traffic]',
      'train_order_swaps: zmiana [manage_traffic]',
      'train_order_swaps: usunięcie [manage_traffic]',
      'crew_rosters: utworzenie [edit_duty_roster]',
      'crew_rosters: zmiana [edit_duty_roster]',
      'crew_rosters: usunięcie [edit_duty_roster]',
      'relief_rosters: utworzenie [edit_duty_roster]',
      'relief_rosters: zmiana [edit_duty_roster]',
      'relief_rosters: usunięcie [edit_duty_roster]',
      'monthly_schedules: utworzenie [edit_monthly_schedule]',
      'monthly_schedules: zmiana [edit_monthly_schedule]',
      'monthly_schedules: usunięcie [edit_monthly_schedule]',
      'incidents: zmiana cudzego zgłoszenia [review_reports]',
      'incidents: usunięcie cudzego zgłoszenia [review_reports]',
      "line_speed_restrictions: zgłoszenie od razu 'confirmed' [manage_traffic]",
      'line_speed_restrictions: potwierdzenie/odwołanie [manage_traffic]',
      'line_closures: zamknięcie odcinka [manage_traffic]',
      'line_closures: zmiana/zakończenie [manage_traffic]',
    ]) {
      assert.equal(actual.get(name), 'allow', name);
    }
    // …i nadal nie jest administratorem.
    for (const name of [
      'users: zmiana stanowiska cudzego konta [admin]',
      'users: założenie konta [admin]',
      'settings: zmiana [admin]',
      'directory: zmiana [admin]',
      'rosters: utworzenie [admin]',
      'beacon_registry: zmiana [admin]',
      'line_speed_restrictions: usunięcie [admin]',
      'run_confirmations: usunięcie (reset sytuacji ruchowej) [admin]',
    ]) {
      assert.equal(actual.get(name), 'deny', name);
    }
  });

  it('dawny maszynista nadal nie edytuje niczego wspólnego, a ograniczenie zgłasza jako pending', async () => {
    const actual = await runCatalog(env, { key: 'old_maszynista_pin', doc: { role: 'maszynista' } });
    const writes = CATALOG.filter((op) => /\[(admin|manage_traffic|edit_duty_roster|edit_monthly_schedule|review_reports|manage_authorizations)\]$/.test(op.name));
    for (const op of writes) assert.equal(actual.get(op.name), 'deny', op.name);
    assert.equal(actual.get("line_speed_restrictions: zgłoszenie 'pending' [tylko BEZ manage_traffic]"), 'allow');
    assert.equal(actual.get('crew_rosters: odczyt dokumentu'), 'allow');
    assert.equal(actual.get('shifts: rozpoczęcie własnej służby'), 'allow');
  });
});

describe('(c) użytkownik nie nada sobie niczego sam', () => {
  const bases = [
    ['dawny maszynista', { role: 'maszynista', phoneNumber: '100' }],
    ['maszynista po zmianie', { ...userDocAsWrittenByApp({ position: 'maszynista' }), phoneNumber: '100' }],
    ['mistrz płacht', { ...userDocAsWrittenByApp({ position: 'mistrz_placht' }), phoneNumber: '100' }],
    // Ma manage_authorizations — wolno mu ruszyć pole `authorizations`,
    // ale to nie może być furtką do reszty dokumentu.
    ['instruktor', { ...userDocAsWrittenByApp({ position: 'instruktor' }), phoneNumber: '100' }],
    ['niezatwierdzony', { role: 'maszynista', approved: false, phoneNumber: '100' }],
  ];

  const forbidden = (base) => [
    ['position', { position: 'kierownik' }],
    ['isAdmin', { isAdmin: true }],
    ['extraCapabilities', { extraCapabilities: ['edit_duty_roster'] }],
    ['role → administrator', { role: 'administrator' }],
    ['role → instruktor', { role: base.role === 'instruktor' ? 'administrator' : 'instruktor' }],
    ['approved', { approved: base.approved === false }],
    ['canUseBreakPlanner', { canUseBreakPlanner: true }],
    ['isBetaTester', { isBetaTester: true }],
    ['tożsamość (firstName)', { firstName: 'Ktoś Inny' }],
    ['numer służbowy', { serviceNumber: '0001' }],
    ['dozwolone pole + isAdmin naraz', { phoneNumber: '200', isAdmin: true }],
    ['dozwolone pole + position naraz', { secondaryPhone: '300', position: 'kierownik' }],
    ['authorizations + isAdmin naraz', { authorizations: { M1: '2026-01-01' }, isAdmin: true }],
    ['authorizations + extraCapabilities naraz', { authorizations: { M1: '2026-01-01' }, extraCapabilities: ['manage_traffic'] }],
  ];

  bases.forEach(([label, base], i) => {
    const uid = `self_${i}`;

    it(`${label}: nie zmieni własnego position / isAdmin / extraCapabilities / role / approved`, async () => {
      await seedUser(uid, base);
      await asUser(env, uid, async (db) => {
        const own = db.doc(`users/${uid}`);
        for (const [what, patch] of forbidden(base)) {
          await assertFails(own.update(patch)).catch((e) => {
            throw new Error(`${label}: udało się zmienić sobie: ${what}`, { cause: e });
          });
        }
        // Podmiana całego dokumentu i skasowanie go też nie przejdą.
        await assertFails(own.set({ role: 'administrator', isAdmin: true }));
        await assertFails(own.delete());
      });
      // Dokument został taki, jaki był.
      assert.deepEqual(await readUser(uid), base);
    });

    it(`${label}: zmieni własny telefon i pozostałe pola z białej listy`, async () => {
      await seedUser(uid, base);
      await asUser(env, uid, async (db) => {
        const own = db.doc(`users/${uid}`);
        await assertSucceeds(own.update({ phoneNumber: '500 600 700' }));
        await assertSucceeds(own.update({ secondaryPhone: '22 000' }));
        await assertSucceeds(own.update({ homeStationLine: 'M1', homeStationCode: 'A1' }));
        await assertSucceeds(own.update({ mustChangePassword: false }));
        await assertSucceeds(own.update({ recoveryEmail: 'jan@example.com' }));
      });
      // Zapisy naprawdę doszły i nie ruszyły niczego poza białą listą.
      assert.deepEqual(await readUser(uid), {
        ...base,
        phoneNumber: '500 600 700',
        secondaryPhone: '22 000',
        homeStationLine: 'M1',
        homeStationCode: 'A1',
        mustChangePassword: false,
        recoveryEmail: 'jan@example.com',
      });
    });
  });

  it('samo pole authorizations we własnym koncie: tylko z uprawnieniem manage_authorizations', async () => {
    await seedUser('self_auth_m', { role: 'maszynista' });
    await seedUser('self_auth_i', userDocAsWrittenByApp({ position: 'instruktor' }));
    const patch = { authorizations: { M1: '2026-01-01' } };
    await asUser(env, 'self_auth_m', (db) => assertFails(db.doc('users/self_auth_m').update(patch)));
    await asUser(env, 'self_auth_i', (db) => assertSucceeds(db.doc('users/self_auth_i').update(patch)));
  });

  it('zalogowany bez dokumentu nie założy sobie konta — ani zwykłego, ani administratora', async () => {
    await asUser(env, 'self_ghost', async (db) => {
      const own = db.doc('users/self_ghost');
      await assertFails(own.set({ role: 'maszynista' }));
      await assertFails(own.set({ isAdmin: true }));
      await assertFails(own.set({ position: 'kierownik', extraCapabilities: ['edit_duty_roster'] }));
    });
    assert.equal(await readUser('self_ghost'), undefined);
  });
});

describe('administrator nie odetnie sam siebie', () => {
  // Blokada w interfejsie (AdminUserEditScreen) nie chroni przed starszą
  // wersją aplikacji ani zapisem spoza niej, a skutek jest nieodwracalny z
  // poziomu aplikacji: jedyny administrator bez flagi albo niezatwierdzony
  // nie ma już jak tego cofnąć.
  const admins = [
    ['dawny administrator (samo role)', { role: 'administrator', phoneNumber: '100' }],
    ['administrator po zmianie', { ...userDocAsWrittenByApp({ position: 'kierownik', isAdmin: true }), phoneNumber: '100' }],
  ];

  admins.forEach(([label, doc], i) => {
    it(`${label}: nie odbierze sobie flagi ani zatwierdzenia, resztę własnego konta zmienia`, async () => {
      const uid = `selfadmin_${i}`;
      await seedUser(uid, doc);
      await asUser(env, uid, async (db) => {
        const own = db.doc(`users/${uid}`);
        await assertFails(own.update({ isAdmin: false, role: 'maszynista' }));
        await assertFails(own.update({ role: 'instruktor', isAdmin: false }));
        await assertFails(own.update({ approved: false }));
        // To, co nie odcina dostępu, administrator nadal zmienia u siebie.
        await assertSucceeds(own.update({ position: 'instruktor' }));
        await assertSucceeds(own.update({ extraCapabilities: ['experimental'] }));
        await assertSucceeds(own.update({ phoneNumber: '500' }));
        await assertSucceeds(own.update({ isAdmin: true, role: 'administrator' }));
      });
    });
  });

  it('innemu administratorowi flagę i zatwierdzenie można odebrać', async () => {
    await seedUser('admin_a', { role: 'administrator' });
    await seedUser('admin_b', userDocAsWrittenByApp({ position: 'maszynista', isAdmin: true }));
    await asUser(env, 'admin_a', async (db) => {
      await assertSucceeds(db.doc('users/admin_b').update({ isAdmin: false, role: 'maszynista' }));
    });
    await seedUser('admin_c', { role: 'administrator' });
    await asUser(env, 'admin_a', async (db) => {
      await assertSucceeds(db.doc('users/admin_c').update({ approved: false }));
    });
  });

  it('dawna flaga w polu role wystarcza, żeby zostać administratorem po zapisie', async () => {
    // Starsza wersja aplikacji zapisuje tylko `role` — taki zapis własnego
    // konta nie może zostać odrzucony tylko dlatego, że nie ma `isAdmin`.
    await seedUser('admin_old_client', { role: 'administrator' });
    await asUser(env, 'admin_old_client', (db) =>
      assertSucceeds(db.doc('users/admin_old_client').update({ role: 'administrator', firstName: 'Jan' })),
    );
  });
});

describe('(d) uprawnienia nadane indywidualnie', () => {
  for (const cap of CAPABILITIES) {
    it(`maszynista z extraCapabilities ['${cap}'] dostaje dokładnie to uprawnienie więcej`, async () => {
      await assertMatchesOracle({
        key: `extra_${cap}`,
        doc: userDocAsWrittenByApp({ position: 'maszynista', extra: [cap] }),
      });
      // Samo pole, bez dawnych przełączników obok — nowe konta, którym
      // przyszłe wersje aplikacji przestaną je zapisywać.
      await assertMatchesOracle({ key: `extra_bare_${cap}`, doc: { position: 'maszynista', extraCapabilities: [cap] } });
    });
  }

  it('edit_duty_roster nadane maszyniście otwiera płachtę i nic poza nią', async () => {
    const actual = await runCatalog(env, {
      key: 'extra_pin',
      doc: { position: 'maszynista', extraCapabilities: ['edit_duty_roster'] },
    });
    assert.equal(actual.get('crew_rosters: zmiana [edit_duty_roster]'), 'allow');
    assert.equal(actual.get('relief_rosters: usunięcie [edit_duty_roster]'), 'allow');
    assert.equal(actual.get('monthly_schedules: zmiana [edit_monthly_schedule]'), 'deny');
    assert.equal(actual.get('train_order_swaps: zmiana [manage_traffic]'), 'deny');
    assert.equal(actual.get('settings: zmiana [admin]'), 'deny');
  });

  it('nadane uprawnienia dokładają się do stanowiska (Mistrz Grafików + manage_traffic)', async () => {
    const actual = await assertMatchesOracle({
      key: 'extra_on_position',
      doc: userDocAsWrittenByApp({ position: 'mistrz_grafikow', extra: ['manage_traffic'] }),
    });
    assert.equal(actual.get('monthly_schedules: zmiana [edit_monthly_schedule]'), 'allow');
    assert.equal(actual.get('line_closures: zamknięcie odcinka [manage_traffic]'), 'allow');
    assert.equal(actual.get('crew_rosters: zmiana [edit_duty_roster]'), 'deny');
  });

  it('dawne canUseBreakPlanner == true nadal daje wgląd w służby wszystkich — i tylko to', async () => {
    for (const actor of [
      { key: 'planner_legacy', doc: { role: 'maszynista', canUseBreakPlanner: true } },
      { key: 'planner_position', doc: { position: 'warsztatowiec', canUseBreakPlanner: true } },
    ]) {
      const actual = await assertMatchesOracle(actor);
      assert.equal(actual.get('shifts: odczyt cudzej służby [review_reports, use_break_planner lub issue_special_orders]'), 'allow');
      assert.equal(actual.get('shifts: lista wszystkich służb [review_reports, use_break_planner lub issue_special_orders]'), 'allow');
      assert.equal(actual.get('shift_motion_samples: odczyt cudzych [review_reports]'), 'deny');
      assert.equal(actual.get('crew_rosters: zmiana [edit_duty_roster]'), 'deny');
    }
  });

  it('use_break_planner w extraCapabilities działa tak samo jak dawny przełącznik', async () => {
    const actual = await assertMatchesOracle({
      key: 'planner_extra',
      doc: { position: 'maszynista', extraCapabilities: ['use_break_planner'] },
    });
    assert.equal(actual.get('shifts: odczyt cudzej służby [review_reports, use_break_planner lub issue_special_orders]'), 'allow');
  });

  it('zepsute pola nie dają dostępu i nie odbierają tego, co własne', async () => {
    const broken = [
      // Napis zamiast listy: `'x' in 'napis'` nie może zadziałać jak nadanie.
      ['bad_extra_string', { position: 'maszynista', extraCapabilities: 'edit_duty_roster' }],
      // Mapa: `klucz in mapa` jest w regułach prawdą — stąd `is list`.
      ['bad_extra_map', { position: 'maszynista', extraCapabilities: { edit_duty_roster: true } }],
      ['bad_extra_number', { position: 'maszynista', extraCapabilities: 42 }],
      ['bad_extra_null', { position: 'maszynista', extraCapabilities: null }],
      ['bad_extra_unknown', { position: 'maszynista', extraCapabilities: ['latanie', 42] }],
      ['bad_planner_string', { position: 'maszynista', canUseBreakPlanner: 'true' }],
      ['bad_position_number', { position: 42 }],
      ['bad_position_null', { position: null }],
      ['bad_position_unknown', { position: 'prezes' }],
      ['bad_position_admin', { position: 'administrator' }],
      ['bad_role_number', { role: 7 }],
    ];
    for (const [key, doc] of broken) {
      const actual = await assertMatchesOracle({ key, doc });
      assert.equal(actual.get('crew_rosters: zmiana [edit_duty_roster]'), 'deny', key);
      assert.equal(actual.get('settings: zmiana [admin]'), 'deny', key);
      assert.equal(actual.get('crew_rosters: odczyt dokumentu'), 'allow', key);
      assert.equal(actual.get('shifts: rozpoczęcie własnej służby'), 'allow', key);
    }
  });

  it('nieznane position spada na dawną rolę, jak positionFromUserData w Darcie', async () => {
    const actor = { key: 'fallback_role', doc: { position: 'prezes', role: 'instruktor' } };
    assert.equal(accessOf(actor, TABLE).position, 'instruktor');
    const actual = await assertMatchesOracle(actor);
    assert.equal(actual.get('crew_rosters: zmiana [edit_duty_roster]'), 'allow');
  });
});

describe('rozkazy szczególne: wydanie → potwierdzenie → wgląd', () => {
  const order = (over) => ({
    kind: 'O',
    place: 'M1',
    station: '',
    number: '3',
    trainLabel: '5/23',
    orderDate: '2026-11-29',
    clauses: [{ templateId: 'o1c', sectionTitle: '1. Nakazuję:', text: 'wykonać pracę pociągu pogotowia…' }],
    issuedByName: 'Dyspozytor',
    recipientName: 'Maszynista',
    status: 'issued',
    ...over,
  });

  it('dyspozytor wydaje, maszynista potwierdza raz, obie strony czytają — nikt nie rusza treści', async () => {
    await seedUser('so_dysp', userDocAsWrittenByApp({ position: 'dyspozytor_metra' }));
    await seedUser('so_masz', userDocAsWrittenByApp({ position: 'maszynista' }));
    await seedUser('so_obcy', userDocAsWrittenByApp({ position: 'maszynista' }));

    await asUser(env, 'so_dysp', (db) =>
      assertSucceeds(db.doc('special_orders/flow1').set(order({ issuedByUid: 'so_dysp', recipientUid: 'so_masz' }))),
    );
    // Postronny maszynista nie przeczyta ani nie potwierdzi cudzego rozkazu.
    await asUser(env, 'so_obcy', async (db) => {
      await assertFails(db.doc('special_orders/flow1').get());
      await assertFails(
        db.doc('special_orders/flow1').update({ status: 'acknowledged', acknowledgedByName: 'Obcy', acknowledgedAt: 1 }),
      );
    });
    await asUser(env, 'so_masz', async (db) => {
      const ref = db.doc('special_orders/flow1');
      await assertSucceeds(ref.get());
      // Potwierdzenie nie może przy okazji poprawić treści…
      await assertFails(ref.update({ status: 'acknowledged', acknowledgedByName: 'M', acknowledgedAt: 1, number: '4' }));
      await assertSucceeds(ref.update({ status: 'acknowledged', acknowledgedByName: 'Maszynista', acknowledgedAt: 1 }));
      // …ani zostać powtórzone, cofnięte czy zamienione na odwołanie.
      await assertFails(ref.update({ status: 'acknowledged', acknowledgedByName: 'Inny', acknowledgedAt: 2 }));
      await assertFails(ref.update({ status: 'issued' }));
      await assertFails(ref.update({ status: 'revoked', revokedByUid: 'so_masz', revokedByName: 'M', revokedAt: 1 }));
      // Rozkaz zostaje do wglądu.
      await assertSucceeds(ref.get());
      await assertFails(ref.delete());
    });
    await asUser(env, 'so_dysp', async (db) => {
      const ref = db.doc('special_orders/flow1');
      const snap = await assertSucceeds(ref.get());
      assert.equal(snap.data().status, 'acknowledged');
      await assertFails(ref.update({ number: '9' }));
      await assertFails(ref.update({ acknowledgedByName: 'Podmieniony' }));
      // Potwierdzony rozkaz nadal można odwołać (np. „do odwołania").
      await assertSucceeds(
        ref.update({ status: 'revoked', revokedByUid: 'so_dysp', revokedByName: 'Dyspozytor', revokedAt: 2, revokeReason: '' }),
      );
      // Odwołanego nie da się odwołać ponownie ani „przywrócić".
      await assertFails(
        ref.update({ status: 'revoked', revokedByUid: 'so_dysp', revokedByName: 'Dyspozytor', revokedAt: 3, revokeReason: 'x' }),
      );
      await assertFails(ref.update({ status: 'issued' }));
    });
  });

  // Aplikacja zapisuje rozkazy TRANSAKCJAMI (patrz SpecialOrderSyncService):
  // każda najpierw czyta dokument, także taki, którego jeszcze nie ma.
  it('transakcje aplikacji: wydanie pod własnym id, potwierdzenie i odwołanie z odczytem stanu', async () => {
    await seedUser('tx_dysp', userDocAsWrittenByApp({ position: 'dyspozytor_metra' }));
    await seedUser('tx_masz', userDocAsWrittenByApp({ position: 'maszynista' }));

    await asUser(env, 'tx_dysp', async (db) => {
      const ref = db.doc('special_orders/tx1');
      // Wydanie: odczyt nieistniejącego dokumentu musi być dozwolony, inaczej
      // ponawialne wydanie pod stałym id kończyłoby się odmową.
      await assertSucceeds(
        db.runTransaction(async (tx) => {
          const snap = await tx.get(ref);
          assert.equal(snap.exists(), false);
          tx.set(ref, order({ issuedByUid: 'tx_dysp', recipientUid: 'tx_masz' }));
        }),
      );
      // Ponowienie: dokument już jest — transakcja nic nie zapisuje.
      await assertSucceeds(
        db.runTransaction(async (tx) => {
          const snap = await tx.get(ref);
          assert.equal(snap.exists(), true);
        }),
      );
    });
    // Maszynista bez uprawnienia nie podejrzy, czy rozkaz o danym id istnieje.
    await asUser(env, 'tx_masz', (db) => assertFails(db.doc('special_orders/nie_ma_takiego').get()));

    await asUser(env, 'tx_masz', (db) =>
      assertSucceeds(
        db.runTransaction(async (tx) => {
          const ref = db.doc('special_orders/tx1');
          const snap = await tx.get(ref);
          assert.equal(snap.data().status, 'issued');
          tx.update(ref, { status: 'acknowledged', acknowledgedByName: 'Maszynista', acknowledgedAt: 1 });
        }),
      ),
    );
    await asUser(env, 'tx_dysp', (db) =>
      assertSucceeds(
        db.runTransaction(async (tx) => {
          const ref = db.doc('special_orders/tx1');
          const snap = await tx.get(ref);
          assert.equal(snap.data().status, 'acknowledged');
          tx.update(ref, {
            status: 'revoked',
            revokedByUid: 'tx_dysp',
            revokedByName: 'Dyspozytor',
            revokedAt: 2,
            revokeReason: '',
          });
        }),
      ),
    );
  });

  it('maszynista nie wyda rozkazu; uprawnienie nadane indywidualnie wystarcza', async () => {
    await seedUser('so_m2', userDocAsWrittenByApp({ position: 'maszynista' }));
    await seedUser('so_dyzurny', userDocAsWrittenByApp({ position: 'maszynista', extra: ['issue_special_orders'] }));
    await asUser(env, 'so_m2', (db) =>
      assertFails(db.doc('special_orders/x1').set(order({ issuedByUid: 'so_m2', recipientUid: 'so_dyzurny' }))),
    );
    await asUser(env, 'so_dyzurny', (db) =>
      assertSucceeds(db.doc('special_orders/x2').set(order({ issuedByUid: 'so_dyzurny', recipientUid: 'so_m2' }))),
    );
  });
});

describe('(e) niezalogowany i niezatwierdzony', () => {
  it('niezalogowany: nic poza odczytem jednego wpisu login_lookup (ekran logowania)', async () => {
    const actual = await runCatalog(env, { key: 'anon', doc: null, auth: false });
    const allowed = [...actual].filter(([, outcome]) => outcome === 'allow').map(([name]) => name);
    assert.deepEqual(allowed, ['login_lookup: odczyt wpisu po numerze [każdy, bez logowania]']);
  });

  // Niezatwierdzone konto musi móc przeczytać własny profil (aplikacja
  // pokazuje z niego ekran "czeka na zatwierdzenie") i poprawić w nim pola
  // z białej listy; służby dotyczą konta, któremu zatwierdzenie cofnięto —
  // własnych, już zapisanych, nie tracimy z oczu. Nic wspólnego nie czyta
  // i niczego nie tworzy.
  const unapprovedMayOnly = [
    'users: odczyt własnego konta',
    'login_lookup: odczyt wpisu po numerze [każdy, bez logowania]',
    'login_lookup: zmiana własnego wpisu',
    'shifts: odczyt własnej służby',
    'shifts: lista własnych służb',
    'shifts: zakończenie własnej służby',
    'shift_motion_samples: odczyt własnych',
  ];

  for (const actor of [
    { key: 'unappr_legacy', doc: { role: 'maszynista', approved: false } },
    { key: 'unappr_new', doc: userDocAsWrittenByApp({ position: 'maszynista', approved: false }) },
    { key: 'unappr_starszy', doc: userDocAsWrittenByApp({ position: 'starszy_maszynista', approved: false }) },
    { key: 'unappr_warsztat', doc: userDocAsWrittenByApp({ position: 'warsztatowiec', approved: false }) },
    // Zablokowanie ma działać także na konta z uprawnieniami — i na
    // administratora: niezatwierdzony nie zarządza niczym.
    { key: 'unappr_instruktor', doc: userDocAsWrittenByApp({ position: 'instruktor', approved: false }) },
    { key: 'unappr_kierownik', doc: userDocAsWrittenByApp({ position: 'kierownik', approved: false }) },
    { key: 'unappr_dyspozytor', doc: userDocAsWrittenByApp({ position: 'dyspozytor_metra', approved: false }) },
    { key: 'unappr_admin', doc: userDocAsWrittenByApp({ position: 'maszynista', isAdmin: true, approved: false }) },
    { key: 'unappr_legacy_admin', doc: { role: 'administrator', approved: false } },
    { key: 'unappr_extra', doc: userDocAsWrittenByApp({ position: 'maszynista', extra: ['edit_duty_roster'], approved: false }) },
    // Zalogowany w Firebase Auth, ale bez dokumentu w /users.
    { key: 'unappr_ghost', doc: null },
  ]) {
    it(`${actor.key}: tylko własny profil i własne, wcześniej zapisane służby`, async () => {
      const actual = await runCatalog(env, actor);
      const allowed = [...actual].filter(([, outcome]) => outcome === 'allow').map(([name]) => name);
      assert.deepEqual(allowed.sort(), [...unapprovedMayOnly].sort());
    });
  }

  it('approved musi być prawdziwym true — napis ani null nie zatwierdzają konta', async () => {
    for (const [key, value] of [
      ['appr_str', 'true'],
      ['appr_null', null],
      ['appr_num', 1],
    ]) {
      const actual = await runCatalog(env, { key, doc: { role: 'maszynista', approved: value } });
      assert.equal(actual.get('crew_rosters: odczyt dokumentu'), 'deny', key);
      assert.equal(actual.get('shifts: rozpoczęcie własnej służby'), 'deny', key);
    }
  });
});
