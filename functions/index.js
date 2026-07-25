const {onCall, HttpsError} = require("firebase-functions/v2/https");
const {onDocumentCreated} = require("firebase-functions/v2/firestore");
const {defineSecret} = require("firebase-functions/params");
const {initializeApp} = require("firebase-admin/app");
const {getFirestore} = require("firebase-admin/firestore");
const logger = require("firebase-functions/logger");

initializeApp();

const geminiApiKey = defineSecret("GEMINI_API_KEY");

// Model wizyjny użyty do odczytu zdjęcia płachty — alias "latest" zamiast
// konkretnej wersji (np. gemini-2.5-flash), bo te bywają wycofywane dla
// nowych kluczy API bez ostrzeżenia (tak było przy pierwszym wdrożeniu) —
// alias sam wskazuje na aktualnie zalecany model Flash. To darmowy poziom
// Gemini API (limit zapytań/minutę, bez karty płatniczej). Jeśli jakość
// odczytu okaże się za słaba na tę bałaganiarską tabelę, warto spróbować
// "gemini-pro-latest" albo wrócić do Anthropic (patrz git historia tego
// pliku — poprzednia wersja wołała Claude Sonnet 5).
const GEMINI_MODEL = "gemini-flash-latest";
const GEMINI_API_URL = "https://generativelanguage.googleapis.com/v1beta/models";

const SHIFT_ASSIGNMENT_SCHEMA = {
  type: "object",
  properties: {
    machinistName: {type: "string"},
    machinistEvidenceNumber: {type: "string"},
    machinistDriverNumber: {type: "string"},
    traineeName: {type: "string"},
    traineeEvidenceNumber: {type: "string"},
    traineeDriverNumber: {type: "string"},
  },
  required: [
    "machinistName",
    "machinistEvidenceNumber",
    "machinistDriverNumber",
    "traineeName",
    "traineeEvidenceNumber",
    "traineeDriverNumber",
  ],
};

const CREW_SCHEMA = {
  type: "object",
  properties: {
    teams: {
      type: "array",
      items: {
        type: "object",
        properties: {
          id: {type: "string", description: "Numer/oznaczenie drużyny dokładnie jak w tabeli, np. 'I', 'D14', 'S26', 'M I'."},
          shift1: SHIFT_ASSIGNMENT_SCHEMA,
          shift2: SHIFT_ASSIGNMENT_SCHEMA,
          shift3: SHIFT_ASSIGNMENT_SCHEMA,
        },
        required: ["id", "shift1", "shift2", "shift3"],
      },
    },
    warnings: {
      type: "array",
      items: {type: "string"},
      description: "Krótkie notatki o polach, których nie dało się jednoznacznie odczytać (nieczytelne pismo, zamazane, niejasny układ) — po polsku.",
    },
  },
  required: ["teams", "warnings"],
};

const RELIEF_SCHEMA = {
  type: "object",
  properties: {
    stations: {
      type: "array",
      items: {
        type: "object",
        properties: {
          name: {type: "string", description: "Oznaczenie stacji/sekcji dokładnie jak w tabeli, np. 'A-7', albo 'Rezerwa' dla osób bez etykiety stacji."},
          entries: {
            type: "array",
            items: {
              type: "object",
              properties: {
                name: {type: "string"},
                evidenceNumber: {type: "string", description: "Numer w nawiasie, opisany w nagłówku jako NR EWID."},
                note: {type: "string", description: "Wszystko inne przy tej osobie: numer maszynisty po ukośnikach, godziny, dopiski typu MORY/SZKOL/M2 — połączone w jeden krótki opis."},
                shift: {type: "integer", description: "1, 2 albo 3 — pod którą kolumną (I ZMIANA / II ZMIANA / III ZMIANA) w tabeli znajduje się ten wpis."},
              },
              required: ["name", "evidenceNumber", "note", "shift"],
            },
          },
        },
        required: ["name", "entries"],
      },
    },
    warnings: {
      type: "array",
      items: {type: "string"},
      description: "Krótkie notatki o polach, których nie dało się jednoznacznie odczytać — po polsku.",
    },
  },
  required: ["stations", "warnings"],
};

const CREW_PROMPT = `To zdjęcie "płachty" — tabeli z podziałem drużyn maszynistów metra na dany dzień.
Kolumny: numer drużyny (cyframi rzymskimi I..XIII, potem D14..D25, S26..S36, czasem "M I" dla
instruktorów), I ZMIANA, II ZMIANA, III ZMIANA. Każda komórka zmiany ma format
"NAZWISKO IMIĘ (numer w nawiasie) /numer po ukośnikach/" — numer w nawiasie to NR EWID
(machinistEvidenceNumber), numer po ukośnikach to numer maszynisty (machinistDriverNumber).
Czasem pod nazwiskiem maszynisty, kursywą/mniejszą czcionką, jest drugie nazwisko — to kursant
przypisany do tej zmiany, ma taki sam format, ale numer maszynisty kursanta to zawsze "000"
(traineeDriverNumber = "000"). Pomarańczowe/żółte podświetlenie nazwiska nie zmienia odczytu —
zignoruj kolor, przepisz tylko tekst. Jeśli jakieś pole jest puste w tabeli, zostaw pusty string.
Jeśli drużyna nie ma w ogóle wpisu w danej zmianie, wszystkie pola tej zmiany zostają puste.
Godziny pracy drużyny (np. "6-14-22", "5-13-21 EL") w tej chwili pomijamy całkowicie — nie
zapisuj ich nigdzie. Przepisz WSZYSTKIE drużyny widoczne na zdjęciu, w kolejności z tabeli.`;

const RELIEF_PROMPT = `To zdjęcie "płachty" rezerwowych maszynistów manewrowych przypisanych do stacji, na dany
dzień. Tabela ma, tak jak płachta drużyn, trzy kolumny zmian: I ZMIANA, II ZMIANA, III ZMIANA — pole
shift (1, 2 albo 3) to numer kolumny, w której fizycznie znajduje się dany wpis, niezależnie od tego,
pod którą stacją jest wymieniony. Format wpisu to zwykle "NAZWISKO IMIĘ (numer w nawiasie) /numer po
ukośnikach/" — numer w nawiasie to numer ewidencyjny (evidenceNumber). Grupuj wpisy pod etykietą
stacji/sekcji widoczną w tabeli (np. "A-7", "A-11") — jeśli kilka osób jest pod jedną etykietą
(także w różnych zmianach), to jedna stacja z kilkoma entries. Wiersze bez żadnej etykiety stacji
(np. na górze tabeli) zbierz razem jako stację o nazwie "Rezerwa". Do pola note wpisz wszystko poza
imieniem/nazwiskiem, numerem ewidencyjnym i zmianą: numer po ukośnikach, godziny przy wpisie, oraz
dopiski typu "MORY", "SZKOL", "M2" jeśli występują przy danej osobie — krótko, jednym zdaniem/frazą.
Przepisz WSZYSTKIE wpisy widoczne na zdjęciu.`;

const GRAFIK_CELL_SCHEMA = {
  type: "object",
  properties: {
    day: {type: "integer", description: "Numer dnia miesiąca (1-31), z nagłówka kolumny nad tą komórką."},
    text: {
      type: "string",
      description:
        "Dokładna treść komórki, litera po literze: pojedyncza cyfra 1/2/3 (numer zmiany), kod " +
        "\"{cyfra}/{oznaczenie}\" (np. \"2/A1\", \"3/M1\", \"1/XX\") gdy tego dnia praca jest w innej " +
        "drużynie/na innej stacji niż zwykle, albo kod nieobecności (np. \"UW\", \"UWych\", \"BHP\", \"BO\" " +
        "i inne — przepisz DOKŁADNIE to co widać, nawet jeśli nie znasz znaczenia skrótu). Pusty string, " +
        "jeśli komórka nie ma żadnego tekstu.",
    },
    dayOff: {
      type: "string",
      description:
        "\"wolne\" jeśli komórka ma WYRAŹNIE niebieskie tło, \"wolneZaSwieto\" jeśli WYRAŹNIE żółte tło, " +
        "inaczej pusty string. Zwykłe białe/szare/lekko zielonkawe (sobota) albo różowawe (niedziela) tło " +
        "kolumny to NIE jest dzień wolny w tym sensie — zostaw pusty string.",
    },
  },
  required: ["day", "text", "dayOff"],
};

const GRAFIK_PERSON_SCHEMA = {
  type: "object",
  properties: {
    name: {
      type: "string",
      description:
        "SAMO nazwisko (i imię jeśli widoczne) z pierwszej kolumny tego wiersza — bez numeru " +
        "ewidencyjnego/osobowego, nawet jeśli jest dopisany pod nazwiskiem mniejszą czcionką.",
    },
    cells: {type: "array", items: GRAFIK_CELL_SCHEMA},
  },
  required: ["name", "cells"],
};

const GRAFIK_SCHEMA = {
  type: "object",
  properties: {
    sections: {
      type: "array",
      items: {
        type: "object",
        properties: {
          label: {
            type: "string",
            description:
              "Nagłówek sekcji dokładnie jak na zdjęciu, np. \"Linia 1 - Drużyna 19\" — albo, dla grupy " +
              "rezerwowych/manewrowych bez podziału na drużyny, kod widoczny nad tabelą (np. \"MPM5\").",
          },
          people: {type: "array", items: GRAFIK_PERSON_SCHEMA},
        },
        required: ["label", "people"],
      },
    },
    legend: {
      type: "array",
      items: {
        type: "object",
        properties: {
          code: {type: "string", description: "Kod z legendy pod sekcją/tabelą, np. \"1\", \"2/M1\", \"3/A1\"."},
          hours: {type: "string", description: "Zakres godzin przypisany temu kodowi w legendzie, np. \"5:00-13:00\"."},
        },
        required: ["code", "hours"],
      },
      description: "WSZYSTKIE wpisy z legendy godzin pod każdą sekcją na zdjęciu (kod -> zakres godzin).",
    },
    warnings: {
      type: "array",
      items: {type: "string"},
      description: "Krótkie notatki o polach, których nie dało się jednoznacznie odczytać — po polsku.",
    },
  },
  required: ["sections", "legend", "warnings"],
};

const GRAFIK_PROMPT = `To zdjęcie "grafiku" — miesięcznego imiennego harmonogramu czasu pracy maszynistów metra.
Tabela ma w nagłówku numery dni miesiąca (1-31) z dniem tygodnia pod spodem. Każda sekcja zaczyna się
etykietą nad grupą wierszy: albo "Linia 1 - Drużyna N" (konkretna drużyna, zwykle 2-4 osoby), albo inny
kod sekcji nad większą grupą nazwisk bez podziału na drużyny — to maszyniści rezerwowi/manewrowi. Rezerwa
bywa podzielona na KILKA osobnych, sąsiadujących ze sobą sekcji o różnych etykietach (np. "Rezerwa A01",
"Rezerwa A07", "Rezerwa A11/A23", a osobno też samo "Rezerwa" bez żadnego oznaczenia stacji — to ogólna
rezerwa, inna grupa niż te ze stacją) — każda z takich sekcji to OSOBNY wpis w polu sections z WŁASNĄ,
dokładnie przepisaną etykietą, nawet jeśli sąsiadują ze sobą na zdjęciu bez wyraźnej przerwy; nie łącz ich
w jedną sekcję i nie zgaduj etykiety, jeśli nie jest czytelna. Pod etykietą sekcji jest kolumna nazwisk
(jedno na wiersz) — każdy wiersz ma dokładnie tyle komórek dnia, ile dni ma miesiąc, wyrównanych do
nagłówka dni.

Kolor tła komórki ma znaczenie tylko wtedy, gdy jest WYRAŹNIE niebieski albo WYRAŹNIE żółty — patrz opis
pola dayOff w schemacie. Naturalne podbarwienie całej kolumny soboty (zielonkawe) albo niedzieli
(różowawe/czerwonawe) to nie jest dzień wolny i nie wpływa na dayOff.

Pod każdą sekcją/tabelą jest legenda tłumacząca kody na godziny (np. "1  5:00-13:00", "2/M1  14:00-22:00",
"3/A1*  22:00-6:00") — przepisz WSZYSTKIE takie wpisy do pola legend z całego zdjęcia, każdy jako osobny
kod i zakres godzin.

Przepisz WSZYSTKIE sekcje, WSZYSTKIE osoby i WSZYSTKIE dni widoczne na zdjęciu — nie pomijaj wierszy ani
kolumn, nawet jeśli komórka jest pusta (wtedy text to pusty string).`;

/**
 * Gemini opisuje typy schematu wielkimi literami (OBJECT/STRING/ARRAY...),
 * w odróżnieniu od standardowego JSON Schema używanego gdzie indziej — ta
 * funkcja rekurencyjnie przerabia jeden wspólny schemat na ten wariant,
 * żeby nie trzymać dwóch kopii tej samej struktury.
 */
function toGeminiSchema(schema) {
  if (Array.isArray(schema)) return schema.map(toGeminiSchema);
  if (schema && typeof schema === "object") {
    const result = {};
    for (const [key, value] of Object.entries(schema)) {
      result[key] = key === "type" && typeof value === "string" ? value.toUpperCase() : toGeminiSchema(value);
    }
    return result;
  }
  return schema;
}

/**
 * Wywołuje Gemini generateContent z jednym lub kilkoma zdjęciami i wymusza
 * odpowiedź w postaci JSON zgodnego z podanym schematem
 * (responseMimeType + responseSchema) — dużo pewniejsze niż proszenie o
 * "czysty JSON" w tekście.
 */
async function callVisionModel({images, prompt, schema, apiKey}) {
  const parts = [
    ...images.map((img) => ({inlineData: {mimeType: img.contentType, data: img.data}})),
    {text: prompt},
  ];

  const response = await fetch(`${GEMINI_API_URL}/${GEMINI_MODEL}:generateContent`, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-goog-api-key": apiKey,
    },
    body: JSON.stringify({
      contents: [{parts}],
      generationConfig: {
        responseMimeType: "application/json",
        responseSchema: toGeminiSchema(schema),
      },
    }),
  });

  if (!response.ok) {
    const text = await response.text().catch(() => "");
    logger.error("Gemini API error", {status: response.status, text});
    throw new HttpsError("internal", `Model wizyjny odpowiedział błędem (${response.status})`);
  }

  const data = await response.json();
  const text = data.candidates && data.candidates[0] && data.candidates[0].content &&
    data.candidates[0].content.parts && data.candidates[0].content.parts[0] &&
    data.candidates[0].content.parts[0].text;
  if (!text) {
    logger.error("Gemini response missing text part", {data});
    throw new HttpsError("internal", "Model nie zwrócił oczekiwanej struktury danych");
  }
  try {
    return JSON.parse(text);
  } catch (e) {
    logger.error("Failed to parse Gemini JSON response", {text});
    throw new HttpsError("internal", "Nie udało się przetworzyć odpowiedzi modelu");
  }
}

/**
 * Odczytuje strukturę płachty (drużyny albo stacje manewrowe) ze zdjęć,
 * wysyłając je do modelu wizyjnego Gemini. Dostępne tylko dla
 * instruktora/administratora — wywołanie kosztuje limit/pieniądze, więc
 * sprawdzamy rolę po stronie serwera, nie ufając samemu faktowi zalogowania.
 */
exports.parseRosterPhoto = onCall(
    // 180s (zamiast 120s) — odczyt grafiku miesięcznego generuje dużo więcej
    // JSON-a na zdjęcie (komórka na każdy dzień x każdą osobę) niż płachta
    // dnia, więc potrzebuje więcej czasu; płachcie to nie szkodzi, ta i tak
    // kończy się dużo szybciej.
    {secrets: [geminiApiKey], region: "europe-west1", timeoutSeconds: 180, memory: "512MiB"},
    async (request) => {
      const uid = request.auth && request.auth.uid;
      if (!uid) {
        throw new HttpsError("unauthenticated", "Wymagane logowanie");
      }

      const userDoc = await getFirestore().collection("users").doc(uid).get();
      const role = userDoc.exists ? userDoc.data().role : null;
      if (role !== "instruktor" && role !== "administrator") {
        throw new HttpsError("permission-denied", "Tylko instruktor lub administrator");
      }

      const {images, docType} = request.data || {};
      if (!Array.isArray(images) || images.length === 0) {
        throw new HttpsError("invalid-argument", "Brak zdjęć do odczytania");
      }
      if (images.length > 6) {
        throw new HttpsError("invalid-argument", "Za dużo zdjęć naraz (maks. 6)");
      }
      for (const img of images) {
        if (!img || typeof img.data !== "string" || typeof img.contentType !== "string") {
          throw new HttpsError("invalid-argument", "Nieprawidłowy format zdjęcia");
        }
      }
      if (docType !== "crew" && docType !== "relief" && docType !== "grafik") {
        throw new HttpsError("invalid-argument", "docType musi być 'crew', 'relief' albo 'grafik'");
      }

      const promptByType = {crew: CREW_PROMPT, relief: RELIEF_PROMPT, grafik: GRAFIK_PROMPT};
      const schemaByType = {crew: CREW_SCHEMA, relief: RELIEF_SCHEMA, grafik: GRAFIK_SCHEMA};
      const result = await callVisionModel({
        images,
        prompt: promptByType[docType],
        schema: schemaByType[docType],
        apiKey: geminiApiKey.value(),
      });

      logger.info("parseRosterPhoto ok", {
        uid,
        docType,
        imageCount: images.length,
        teamCount: docType === "crew" ? (result.teams || []).length : undefined,
        stationCount: docType === "relief" ? (result.stations || []).length : undefined,
        sectionCount: docType === "grafik" ? (result.sections || []).length : undefined,
      });

      return result;
    },
);

// ---------------------------------------------------------------------
// Autoryzacje: migracja jednorazowa + automatyczne przedłużanie
// ---------------------------------------------------------------------

// Jednorazowe przemapowanie starych kodów autoryzacji (M1/M2/METROPOLIS/
// INSPIRO/SKODA) na nowy schemat tabor+linia (patrz
// lib/models/machinist_authorization.dart) — wywoływane ręcznie przez
// administratora (patrz AdminService.migrateLegacyAuthorizations), nigdy
// automatycznie. Idempotentne: po jednym udanym przebiegu każdy kod trafia
// w gałąź "bez zmian", więc powtórne uruchomienie zgłasza usersChanged: 0.
const LEGACY_AUTHORIZATION_REMAP = {
  // Czysta autoryzacja liniowa, zastąpiona nowymi kategoriami tabor+linia —
  // porzucona, nie ma na co ją przepisać.
  M1: null,
  M2: null,
  METROPOLIS: ["ALSTOM"],
  // Brak informacji o linii w starych danych — nadajemy OBIE nowe kategorie
  // zamiast zgadywać, żeby nikomu nie zawęzić już posiadanych uprawnień.
  INSPIRO: ["SIEMENS_M1", "SIEMENS_M2"],
  SKODA: ["SKODA_M1", "SKODA_M2"],
};

function migrateAuthorizationsArray(authorizations) {
  if (!Array.isArray(authorizations)) return {next: authorizations, changed: false};
  let changed = false;
  const next = [];
  for (const entry of authorizations) {
    const code = entry && entry.type;
    if (Object.prototype.hasOwnProperty.call(LEGACY_AUTHORIZATION_REMAP, code)) {
      changed = true;
      const newCodes = LEGACY_AUTHORIZATION_REMAP[code];
      if (newCodes) {
        for (const newCode of newCodes) {
          next.push({...entry, type: newCode});
        }
      }
      // newCodes === null => porzucone, świadomie nic nie dodajemy
    } else {
      next.push(entry);
    }
  }
  return {next, changed};
}

exports.migrateLegacyAuthorizations = onCall(
    {region: "europe-west1"},
    async (request) => {
      const uid = request.auth && request.auth.uid;
      if (!uid) {
        throw new HttpsError("unauthenticated", "Wymagane logowanie");
      }
      const db = getFirestore();
      const callerDoc = await db.collection("users").doc(uid).get();
      const callerRole = callerDoc.exists ? callerDoc.data().role : null;
      if (callerRole !== "administrator") {
        throw new HttpsError("permission-denied", "Tylko administrator");
      }

      const usersSnap = await db.collection("users").get();
      let usersChanged = 0;
      let batch = db.batch();
      let opsInBatch = 0;

      for (const doc of usersSnap.docs) {
        const {next, changed} = migrateAuthorizationsArray(doc.data().authorizations);
        if (!changed) continue;
        batch.update(doc.ref, {authorizations: next});
        usersChanged += 1;
        opsInBatch += 1;
        if (opsInBatch >= 400) {
          await batch.commit();
          batch = db.batch();
          opsInBatch = 0;
        }
      }
      if (opsInBatch > 0) {
        await batch.commit();
      }

      logger.info("migrateLegacyAuthorizations ok", {uid, usersChanged});
      return {usersChanged};
    },
);

// Zakresy numerów pociągów wg serii — zsynchronizowane RĘCZNIE z
// assets/fleet.json (modelGroups); Cloud Functions nie mają dostępu do
// assets Fluttera w runtime, więc trzeba to trzymać zgodne w obu miejscach.
const FLEET_TRAIN_NUMBER_RANGES = [
  {min: 1, max: 15, splitByLine: false, code: "SERIA_81"},
  {min: 16, max: 33, splitByLine: false, code: "ALSTOM"},
  {min: 34, max: 40, splitByLine: false, code: "TOJKA"},
  {min: 41, max: 75, splitByLine: true, m1Code: "SIEMENS_M1", m2Code: "SIEMENS_M2"},
  {min: 76, max: 112, splitByLine: true, m1Code: "SKODA_M1", m2Code: "SKODA_M2"},
];

function resolveAuthorizationCode(trainNumberRaw, lineName) {
  const digits = String(trainNumberRaw || "").replace(/\D/g, "");
  if (!digits) return null;
  const number = parseInt(digits, 10);
  if (!Number.isFinite(number)) return null;

  for (const range of FLEET_TRAIN_NUMBER_RANGES) {
    if (number < range.min || number > range.max) continue;
    if (!range.splitByLine) return range.code;
    if (lineName === "M1") return range.m1Code;
    if (lineName === "M2") return range.m2Code;
    return null;
  }
  return null;
}

// Automatyczne przedłużenie autoryzacji przy rozpoczęciu służby danym
// taborem (patrz lib/models/machinist_authorization.dart, updatedBy:
// "system"). Wyzwalane na START służby, nie na koniec — zawieszona/
// zapomniana służba nigdy się sama nie kończy w tej aplikacji, więc koniec
// byłby zawodnym sygnałem — i tylko dla realnie prowadzących służbę
// (maszynista/starszy maszynista). Shift.role to już EFEKTYWNA rola danego
// dnia (patrz start_shift_screen.dart), więc instruktor/administrator
// świadomie testujący "jako maszynista" poprawnie się liczy, a ich zwykłe
// dni jako instruktor/administrator — nie.
exports.extendAuthorizationOnShiftStart = onDocumentCreated(
    {document: "shifts/{shiftId}", region: "europe-west1"},
    async (event) => {
      const shift = event.data && event.data.data();
      if (!shift) return;

      if (shift.role !== "maszynista" && shift.role !== "starszy_maszynista") return;
      if (shift.lineName !== "M1" && shift.lineName !== "M2") return;
      if (!shift.uid || !shift.trainNumber) return;

      const authCode = resolveAuthorizationCode(shift.trainNumber, shift.lineName);
      if (!authCode) return;

      const startedAt = shift.startedAt;
      if (!startedAt || typeof startedAt.toDate !== "function") return;
      // Data samej służby (nie "teraz" w chwili wykonania) — deterministyczne,
      // więc powtórne dostarczenie tego samego zdarzenia (Firestore triggers
      // v2 gwarantują co-najmniej-raz, nie dokładnie-raz) liczy dokładnie tę
      // samą datę i poniższe "nigdy nie cofaj" robi z tego bezpieczny no-op.
      const lastRideAtIso = startedAt.toDate().toISOString();

      const db = getFirestore();
      const userRef = db.collection("users").doc(shift.uid);

      await db.runTransaction(async (tx) => {
        const userSnap = await tx.get(userRef);
        if (!userSnap.exists) return;
        const authorizations = Array.isArray(userSnap.data().authorizations) ?
          userSnap.data().authorizations : [];
        const index = authorizations.findIndex((a) => a && a.type === authCode);

        if (index === -1) {
          const next = [...authorizations, {
            type: authCode,
            lastRideAt: lastRideAtIso,
            updatedBy: "system",
          }];
          tx.update(userRef, {authorizations: next});
          return;
        }

        const existing = authorizations[index];
        const existingDate = existing && existing.lastRideAt ? new Date(existing.lastRideAt) : null;
        const newDate = new Date(lastRideAtIso);
        // Nigdy nie cofamy — chroni ręczną korektę instruktora i (razem z
        // deterministyczną datą wyżej) sprawia, że redelivery jest no-opem.
        if (existingDate && existingDate >= newDate) return;

        const next = [...authorizations];
        next[index] = {...existing, lastRideAt: lastRideAtIso, updatedBy: "system"};
        tx.update(userRef, {authorizations: next});
      });

      logger.info("extendAuthorizationOnShiftStart ok", {uid: shift.uid, authCode});
    },
);
