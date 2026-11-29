'use strict';

// Testy storage.rules na emulatorze: pliki grafików wgrywa i kasuje
// wyłącznie administrator aplikacji (flaga `isAdmin` albo dawne
// `role == 'administrator'`), czyta każdy zalogowany.
//
// storage.rules sięga do Firestore (firestore.get), więc potrzebne są OBA
// emulatory: `--only firestore,storage` (patrz README.md). Przy samym
// `--only firestore` te testy są pomijane z wyraźnym komunikatem, a nie
// udają, że przeszły.

const { after, before, describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { assertFails, assertSucceeds, initializeTestEnvironment } = require('@firebase/rules-unit-testing');

const { readRepoFile, userDocAsWrittenByApp } = require('./support');

const STORAGE_RUNNING = Boolean(process.env.FIREBASE_STORAGE_EMULATOR_HOST);
const SKIP = STORAGE_RUNNING ? false : 'emulator Storage nie działa — uruchom z --only firestore,storage';

const FILE = 'rosters/2026-11/grafik.jpg';
const BYTES = new Uint8Array([1, 2, 3]);

describe('storage.rules: pliki grafików', { skip: SKIP }, () => {
  let env;

  // Kto próbuje: klucz -> dokument w /users (null = zalogowany bez
  // dokumentu). Wartość `admin` to oczekiwanie zapisane wprost.
  const actors = [
    { key: 'adm_flag', admin: true, doc: userDocAsWrittenByApp({ position: 'maszynista', isAdmin: true }) },
    // Sama flaga, dawne pole role mówi co innego — reguła ma czytać flagę.
    { key: 'adm_flag_only', admin: true, doc: { position: 'warsztatowiec', role: 'maszynista', isAdmin: true } },
    { key: 'adm_no_role', admin: true, doc: { isAdmin: true } },
    // Konto sprzed stanowisk: bez pola isAdmin.
    { key: 'adm_legacy', admin: true, doc: { role: 'administrator' } },
    { key: 'instruktor_legacy', admin: false, doc: { role: 'instruktor' } },
    { key: 'maszynista_legacy', admin: false, doc: { role: 'maszynista' } },
    { key: 'kierownik', admin: false, doc: userDocAsWrittenByApp({ position: 'kierownik' }) },
    { key: 'mistrz_grafikow', admin: false, doc: userDocAsWrittenByApp({ position: 'mistrz_grafikow' }) },
    // Wszystkie uprawnienia nadane indywidualnie to nadal nie administrator.
    {
      key: 'all_extras',
      admin: false,
      doc: { position: 'maszynista', extraCapabilities: ['edit_monthly_schedule', 'edit_duty_roster', 'experimental'] },
    },
    { key: 'flag_string', admin: false, doc: { position: 'maszynista', isAdmin: 'true' } },
    { key: 'no_fields', admin: false, doc: { firstName: 'Bez', lastName: 'Pól' } },
    { key: 'no_doc', admin: false, doc: null },
  ];

  before(async () => {
    env = await initializeTestEnvironment({
      projectId: 'demo-maszynista',
      firestore: { rules: readRepoFile('firestore.rules') },
      storage: { rules: readRepoFile('storage.rules') },
    });
    await env.clearFirestore();
    await env.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      for (const actor of actors) {
        if (actor.doc != null) await db.doc(`users/st_${actor.key}`).set(actor.doc);
      }
    });
  });

  after(async () => {
    await env?.cleanup();
  });

  async function seedFile() {
    await env.withSecurityRulesDisabled((ctx) => ctx.storage().ref(FILE).put(BYTES).then(() => undefined));
  }

  for (const actor of actors) {
    it(`${actor.key}: ${actor.admin ? 'wgrywa i kasuje' : 'tylko czyta'}`, async () => {
      await seedFile();
      const storage = env.authenticatedContext(`st_${actor.key}`).storage();
      const check = actor.admin ? assertSucceeds : assertFails;

      // Odczyt: każdy zalogowany, bez zaglądania do Firestore.
      await assertSucceeds(storage.ref(FILE).getDownloadURL());
      await check(storage.ref(`rosters/2026-11/nowy_${actor.key}.jpg`).put(BYTES).then(() => undefined));
      await check(storage.ref(FILE).put(BYTES).then(() => undefined));
      await check(storage.ref(FILE).delete());
    });
  }

  it('niezalogowany: ani odczytu, ani zapisu', async () => {
    await seedFile();
    const storage = env.unauthenticatedContext().storage();
    await assertFails(storage.ref(FILE).getDownloadURL());
    await assertFails(storage.ref('rosters/2026-11/anon.jpg').put(BYTES).then(() => undefined));
    await assertFails(storage.ref(FILE).delete());
  });

  it('poza katalogiem rosters nie wolno nic — nawet administratorowi', async () => {
    const storage = env.authenticatedContext('st_adm_flag').storage();
    await assertFails(storage.ref('inne/plik.jpg').put(BYTES).then(() => undefined));
    await assertFails(storage.ref('inne/plik.jpg').getDownloadURL());
  });

  it('lista aktorów obejmuje oba sposoby bycia administratorem', () => {
    // Zabezpieczenie samego testu: gdyby ktoś wyciął dawną rolę z listy,
    // zgodność wstecz przestałaby być sprawdzana po cichu.
    assert.ok(actors.some((a) => a.admin && a.doc.isAdmin === true && a.doc.role !== 'administrator'));
    assert.ok(actors.some((a) => a.admin && a.doc.role === 'administrator' && a.doc.isAdmin === undefined));
  });
});
