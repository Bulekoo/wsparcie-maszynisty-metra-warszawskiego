const {onCall, HttpsError} = require("firebase-functions/v2/https");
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
    {secrets: [geminiApiKey], region: "europe-west1", timeoutSeconds: 120, memory: "512MiB"},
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
      if (docType !== "crew" && docType !== "relief") {
        throw new HttpsError("invalid-argument", "docType musi być 'crew' albo 'relief'");
      }

      const isCrew = docType === "crew";
      const result = await callVisionModel({
        images,
        prompt: isCrew ? CREW_PROMPT : RELIEF_PROMPT,
        schema: isCrew ? CREW_SCHEMA : RELIEF_SCHEMA,
        apiKey: geminiApiKey.value(),
      });

      logger.info("parseRosterPhoto ok", {
        uid,
        docType,
        imageCount: images.length,
        teamCount: isCrew ? (result.teams || []).length : undefined,
        stationCount: !isCrew ? (result.stations || []).length : undefined,
      });

      return result;
    },
);
