const {onCall, HttpsError} = require("firebase-functions/v2/https");
const {onDocumentCreated} = require("firebase-functions/v2/firestore");
const {defineSecret} = require("firebase-functions/params");
const {initializeApp} = require("firebase-admin/app");
const {getFirestore} = require("firebase-admin/firestore");
const logger = require("firebase-functions/logger");
const fs = require("node:fs/promises");
const path = require("node:path");
const {createHash} = require("node:crypto");

initializeApp();

const anthropicApiKey = defineSecret("ANTHROPIC_API_KEY");

// Model wizyjny użyty do odczytu zdjęcia płachty. Przeszliśmy tu z Gemini
// (darmowy poziom) na Claude, bo Gemini zbyt często odpowiadał błędem 503
// (model przeciążony) — Claude jest płatny za zapytanie, ale bez tego
// problemu. Zaczęliśmy od Haiku (najtańszy/najszybszy), ale na realnej,
// gęstej płachcie (weekend M1) gubił całe drużyny i osoby w wieloosobowych
// komórkach — potwierdzone porównaniem z ręcznym odczytem tego samego
// zdjęcia. Sonnet jest droższy, ale to jedyny sposób na wiarygodny odczyt
// tak bałaganiarskiej tabeli.
const CLAUDE_MODEL = "claude-sonnet-5";
const CLAUDE_API_URL = "https://api.anthropic.com/v1/messages";

// Limit tokenów wyjścia narzędzia (patrz callVisionModel/tool_choice) — musi
// pomieścić CAŁĄ strukturę odpowiedzi w jednym kawałku, bo ucięcie w
// połowie generowania JSON-a nie daje częściowego wyniku, tylko pusty obiekt
// (potwierdzone w praktyce: płachta drużyn z ok. 36 drużyn x 3 zmiany
// ucinała się na starym limicie 8192 ze stopReason "max_tokens" i pustym
// odczytem). Grafik miesięczny generuje wielokrotnie więcej JSON-a niż
// płachta dnia (komórka na każdy dzień x każdą osobę), stąd osobny, dużo
// wyższy limit.
const CLAUDE_MAX_TOKENS_BY_TYPE = {
  crew: 16000,
  relief: 16000,
  // Odczytuje obie struktury z jednego zdjęcia naraz (patrz COMBINED_PROMPT)
  // — potrzebuje więcej niż pojedynczy typ, ale nie sumy obu (jedna kartka
  // ma fizycznie mniej wierszy niż dwie osobne pełne płachty).
  combined: 24000,
  grafik: 32000,
};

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
          name: {
            type: "string",
            description:
              "Oznaczenie stacji ZNORMALIZOWANE do formatu litera+cyfry BEZ spacji i BEZ myślnika między nimi " +
              "(np. 'A7', 'A11', 'C21') — na zdjęciu bywa zapisane z spacją ('A 7') albo z myślnikiem ('A-7'), " +
              "zawsze zapisz to samo, znormalizowane 'A7'. Albo 'Rezerwa' dla osób bez żadnej etykiety stacji.",
          },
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

// Weekendowa płachta M1 i wszystkie płachty M2 mieszczą drużyny i rezerwę
// manewrową na JEDNEJ kartce (w przeciwieństwie do zwykłej płachty M1 w
// dzień powszedni, gdzie to dwie osobne kartki/zdjęcia) — bez tego trybu
// instruktor musiałby przycinać zdjęcie albo tracić część wpisów przy
// odczycie jako sam "crew" albo sam "relief". Współdzieli podschematy z
// CREW_SCHEMA/RELIEF_SCHEMA zamiast je duplikować.
const COMBINED_SCHEMA = {
  type: "object",
  properties: {
    teams: CREW_SCHEMA.properties.teams,
    stations: RELIEF_SCHEMA.properties.stations,
    warnings: {
      type: "array",
      items: {type: "string"},
      description: "Krótkie notatki o polach, których nie dało się jednoznacznie odczytać — po polsku.",
    },
  },
  required: ["teams", "stations", "warnings"],
};

const CREW_PROMPT = `To zdjęcie "płachty" — tabeli z podziałem drużyn maszynistów metra na dany dzień.
Kolumny: numer drużyny (cyframi rzymskimi I..XIII, potem D14..D25, S26..S36, czasem "M I" dla
instruktorów — to OSOBNA drużyna instruktorów, nie to samo co drużyna "I"; nie pomyl ich i nie zgub
żadnej z nich), I ZMIANA, II ZMIANA, III ZMIANA. Każda komórka zmiany ma format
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
stacji/sekcji widoczną w tabeli — zapisz etykietę ZNORMALIZOWANĄ, litera+cyfry BEZ spacji/myślnika
między nimi (np. "A7", "A11", nawet gdy na zdjęciu jest "A 7" albo "A-7"). WAŻNE: gdy pod jedną
etykietą stacji jest KILKA osób w tej samej komórce/kolumnie zmiany (kolejne wiersze BEZ powtórzonej
etykiety obok każdego z nich — etykieta stoi tylko przy pierwszym z nich albo z boku całej grupy), to
WSZYSTKIE należą do TEJ SAMEJ stacji, nie tylko pierwsza/pierwsze dwie osoby — nie twórz dla
pozostałych osobnej "Rezerwy" tylko dlatego, że nie mają etykiety powtórzonej przy swoim wierszu.
Wiersze faktycznie bez ŻADNEJ etykiety stacji w pobliżu (np. osobny blok na górze tabeli) zbierz razem
jako stację o nazwie "Rezerwa". Do pola note wpisz wszystko poza imieniem/nazwiskiem, numerem
ewidencyjnym i zmianą: numer po ukośnikach, godziny przy wpisie, oraz dopiski typu "MORY", "SZKOL",
"M2", "PM", "PM/D22" i podobne jeśli występują przy danej osobie — krótko, jednym zdaniem/frazą.
Przepisz WSZYSTKIE wpisy widoczne na zdjęciu, każdą osobę osobno, nawet gdy w jednej komórce jest ich
więcej niż dwie.`;

const COMBINED_PROMPT = `To zdjęcie "płachty" na dany dzień, na której drużyny maszynistów I rezerwa manewrowa są
razem na JEDNEJ kartce (zamiast dwóch osobnych, jak to zwykle bywa) — typowe dla weekendu na linii M1 i dla
linii M2. Musisz rozpoznać, do której z dwóch struktur należy każdy wiersz/sekcja, i zapisać je w
odpowiednim polu wyjściowym.

DRUŻYNY (pole teams) — wiersze oznaczone numerem drużyny: cyframi rzymskimi (I..XIII), potem kodami
LITERA+CYFRY typu D14..D25, S26..S36 (te są WCIĄŻ drużynami, nawet jeśli mają wypełnioną tylko jedną
zmianę i wyglądają "ubogo" jak wpis rezerwy — liczy się to, że są w GÓRNEJ tabeli razem z drużynami
rzymskimi, nie że mają etykietę stacji), czasem "M I" dla instruktorów — NIE gub tego wiersza, "M I" to
osobna drużyna instruktorów, nie to samo co drużyna "I". Kolumny zmian: I ZMIANA, II ZMIANA, III ZMIANA.
Format komórki: "NAZWISKO IMIĘ (numer w nawiasie) /numer po ukośnikach/" — numer w nawiasie to NR EWID
(machinistEvidenceNumber), numer po ukośnikach to numer maszynisty (machinistDriverNumber). Drugie
nazwisko pod maszynistą, mniejszą czcionką/kursywą, to kursant tej zmiany — traineeDriverNumber zawsze
"000". Puste pole/zmianę zostaw jako puste stringi. Godziny pracy drużyny pomijamy całkowicie.

REZERWA MANEWROWA (pole stations) — wiersze/sekcje z osobnej, DOLNEJ tabeli, oznaczone etykietą STACJI
(litera+cyfry linii metra, np. "A7", "A11", "C21"), NIE numerem/kodem drużyny — to jest właśnie różnica
względem drużyn powyżej. Zapisz etykietę ZNORMALIZOWANĄ, bez spacji/myślnika między literą a cyframi,
nawet gdy na zdjęciu jest "A 7" albo "A-7". Też trzy kolumny zmian, ale pole shift (1/2/3) to numer
kolumny fizycznie zawierającej wpis, niezależnie pod którą stacją jest wymieniony. Format wpisu jak
wyżej, numer w nawiasie to evidenceNumber. WAŻNE: gdy pod jedną etykietą stacji jest KILKA osób w tej
samej komórce/kolumnie zmiany (kolejne wiersze BEZ powtórzonej etykiety przy każdym z nich), to
WSZYSTKIE należą do TEJ SAMEJ stacji — nie twórz dla pozostałych osobnej "Rezerwy" tylko dlatego, że
etykieta nie jest powtórzona przy ich wierszu. Wiersze faktycznie bez żadnej etykiety stacji w pobliżu
zbierz jako stację "Rezerwa". Do pola note wpisz wszystko poza imieniem/nazwiskiem/numerem/zmianą: numer
po ukośnikach, godziny, dopiski typu "MORY"/"SZKOL"/"M2"/"PM"/"PM/D22" i podobne.

Przepisz WSZYSTKIE drużyny i WSZYSTKIE wpisy rezerwy widoczne na zdjęciu, każdą osobę osobno (nawet gdy
w jednej komórce jest ich więcej niż dwie), każde do właściwego pola.`;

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
 * Wywołuje Claude Messages API z jednym lub kilkoma zdjęciami i wymusza
 * strukturalną odpowiedź przez narzędzie (tool_choice wskazujące na jedyne
 * dostępne narzędzie, którego input_schema to podany schemat) — dużo
 * pewniejsze niż proszenie o "czysty JSON" w tekście, i nie wymaga (w
 * przeciwieństwie do Gemini) osobnego przerabiania schematu, bo Claude
 * przyjmuje standardowy JSON Schema wprost.
 */
async function callVisionModel({images, prompt, schema, apiKey, maxTokens}) {
  const content = [
    ...images.map((img) => ({
      type: "image",
      source: {type: "base64", media_type: img.contentType, data: img.data},
    })),
    {type: "text", text: prompt},
  ];
  const body = JSON.stringify({
    model: CLAUDE_MODEL,
    max_tokens: maxTokens,
    messages: [{role: "user", content}],
    tools: [{name: "extract_roster_data", description: "Zwraca odczytane dane w ustalonej strukturze.", input_schema: schema}],
    tool_choice: {type: "tool", name: "extract_roster_data"},
  });

  // Claude bywa chwilowo przeciążony (529) albo ogranicza liczbę zapytań na
  // minutę (429) — oba znikają same po kilku sekundach, więc krótko
  // ponawiamy z narastającym odstępem zamiast od razu poddawać się
  // użytkownikowi jednym nieudanym zapytaniem.
  const maxAttempts = 3;
  const retryableStatuses = new Set([429, 500, 502, 503, 529]);
  let response;
  for (let attempt = 1; attempt <= maxAttempts; attempt++) {
    response = await fetch(CLAUDE_API_URL, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-api-key": apiKey,
        "anthropic-version": "2023-06-01",
      },
      body,
    });
    if (response.ok) break;
    const text = await response.text().catch(() => "");
    logger.error("Claude API error", {status: response.status, text, attempt});
    if (!retryableStatuses.has(response.status) || attempt === maxAttempts) {
      throw new HttpsError("internal", `Model wizyjny odpowiedział błędem (${response.status})`);
    }
    await new Promise((resolve) => setTimeout(resolve, 1000 * attempt));
  }

  const data = await response.json();
  const toolUse = Array.isArray(data.content) && data.content.find((block) => block.type === "tool_use");
  if (data.stop_reason === "max_tokens") {
    // Odpowiedź ucięta w połowie generowania JSON-a nie daje częściowego
    // wyniku, tylko pusty/niekompletny obiekt (patrz komentarz przy
    // CLAUDE_MAX_TOKENS_BY_TYPE) — logujemy to jawnie, bo inaczej wygląda
    // dokładnie jak "brak błędu, ale pusty odczyt", co jest mylące.
    logger.error("Claude response truncated by max_tokens", {usage: data.usage});
    throw new HttpsError("internal", "Model wizyjny nie zmieścił odpowiedzi w limicie — zgłoś to, żeby podnieść limit");
  }
  if (!toolUse || typeof toolUse.input !== "object") {
    logger.error("Claude response missing tool_use block", {data});
    throw new HttpsError("internal", "Model nie zwrócił oczekiwanej struktury danych");
  }
  return toolUse.input;
}

/**
 * Odczytuje strukturę płachty (drużyny albo stacje manewrowe) ze zdjęć,
 * wysyłając je do modelu wizyjnego Claude. Dostępne tylko dla
 * instruktora/administratora — wywołanie kosztuje pieniądze, więc
 * sprawdzamy rolę po stronie serwera, nie ufając samemu faktowi zalogowania.
 */
exports.parseRosterPhoto = onCall(
    // 180s (zamiast 120s) — odczyt grafiku miesięcznego generuje dużo więcej
    // JSON-a na zdjęcie (komórka na każdy dzień x każdą osobę) niż płachta
    // dnia, więc potrzebuje więcej czasu; płachcie to nie szkodzi, ta i tak
    // kończy się dużo szybciej.
    {secrets: [anthropicApiKey], region: "europe-west1", timeoutSeconds: 180, memory: "512MiB"},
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
      if (docType !== "crew" && docType !== "relief" && docType !== "combined" && docType !== "grafik") {
        throw new HttpsError("invalid-argument", "docType musi być 'crew', 'relief', 'combined' albo 'grafik'");
      }

      const promptByType = {crew: CREW_PROMPT, relief: RELIEF_PROMPT, combined: COMBINED_PROMPT, grafik: GRAFIK_PROMPT};
      const schemaByType = {crew: CREW_SCHEMA, relief: RELIEF_SCHEMA, combined: COMBINED_SCHEMA, grafik: GRAFIK_SCHEMA};
      const result = await callVisionModel({
        images,
        prompt: promptByType[docType],
        schema: schemaByType[docType],
        apiKey: anthropicApiKey.value(),
        maxTokens: CLAUDE_MAX_TOKENS_BY_TYPE[docType],
      });

      // Zaobserwowany w praktyce błąd modelu: zamiast normalnie skończyć,
      // wpada w pętlę powtórzeń i zwraca tysiące niemal identycznych wpisów
      // (np. 12305 "drużyn" zamiast realnych ~16) — mimo poprawnego,
      // nieuciętego JSON-a (stop_reason inny niż max_tokens), więc
      // callVisionModel tego nie łapie. Bez tej zapory taka odpowiedź
      // trafiłaby do klienta i zawiesiła/wywaliła aplikację przy próbie
      // zbudowania tysięcy widoków. Limity dalece powyżej realnych wartości
      // (płachta ma maks. ok. 40 drużyn, kilkanaście stacji) — to wyłącznie
      // siatka bezpieczeństwa, nie prawdziwe ograniczenie funkcjonalne.
      const MAX_PLAUSIBLE_TEAMS = 100;
      const MAX_PLAUSIBLE_STATIONS = 60;
      const MAX_PLAUSIBLE_SECTIONS = 200;
      const teamCount = Array.isArray(result.teams) ? result.teams.length : 0;
      const stationCount = Array.isArray(result.stations) ? result.stations.length : 0;
      const sectionCount = Array.isArray(result.sections) ? result.sections.length : 0;
      if (teamCount > MAX_PLAUSIBLE_TEAMS || stationCount > MAX_PLAUSIBLE_STATIONS || sectionCount > MAX_PLAUSIBLE_SECTIONS) {
        logger.error("parseRosterPhoto returned implausible counts, rejecting", {
          uid, docType, imageCount: images.length, teamCount, stationCount, sectionCount,
        });
        throw new HttpsError(
            "internal",
            "Model zwrócił nierealistycznie dużo wpisów (prawdopodobnie zapętlił się) — spróbuj ponownie, " +
            "ewentualnie z mniejszą liczbą zdjęć naraz",
        );
      }

      logger.info("parseRosterPhoto ok", {
        uid,
        docType,
        imageCount: images.length,
        teamCount: docType === "crew" || docType === "combined" ? (result.teams || []).length : undefined,
        stationCount: docType === "relief" || docType === "combined" ? (result.stations || []).length : undefined,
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

/// Materiał egzaminu okresowego (pytania + grafiki z instrukcji HMI/DDU).
///
/// Leży w pakiecie funkcji, a NIE w assetach aplikacji, celowo: assety
/// Fluttera trafiają do builda webowego i każdy, kto zna adres strony, mógł
/// je pobrać bez logowania (potwierdzone: assets/assets/exam_questions/
/// questions.json zwracało 200). Źródło funkcji nie jest publicznie
/// pobieralne, a tu dodatkowo wymagamy zalogowanego i zatwierdzonego konta.
///
/// Wszystko idzie jedną odpowiedzią (~950 KB po base64), bo klient i tak
/// zapisuje to w pamięci podręcznej na dysku — dzięki temu egzamin działa
/// offline po pierwszym pobraniu, tak jak działał na assetach.
exports.getExamMaterial = onCall(
    {region: "europe-west1", memory: "512MiB"},
    async (request) => {
      const uid = request.auth && request.auth.uid;
      if (!uid) {
        throw new HttpsError("unauthenticated", "Wymagane logowanie");
      }
      const userDoc = await getFirestore().collection("users").doc(uid).get();
      if (!userDoc.exists) {
        throw new HttpsError("permission-denied", "Brak profilu użytkownika");
      }
      // Konta sprzed wprowadzenia flagi `approved` traktujemy jako
      // zatwierdzone — ta sama zasada co w firestore.rules (isApproved).
      if (userDoc.data().approved === false) {
        throw new HttpsError("permission-denied", "Konto niezatwierdzone");
      }

      const dir = path.join(__dirname, "exam_data");
      const questions = await fs.readFile(path.join(dir, "questions.json"), "utf8");

      const imagesDir = path.join(dir, "images");
      const images = {};
      const walk = async (current, prefix) => {
        for (const entry of await fs.readdir(current, {withFileTypes: true})) {
          const full = path.join(current, entry.name);
          const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
          if (entry.isDirectory()) {
            await walk(full, rel);
          } else {
            images[rel] = (await fs.readFile(full)).toString("base64");
          }
        }
      };
      await walk(imagesDir, "");

      return {
        // Zmiana treści pytań zmienia wersję, więc klient wie, że ma odświeżyć
        // pamięć podręczną, zamiast trzymać stary zestaw w nieskończoność.
        version: createHash("sha1").update(questions).digest("hex").slice(0, 12),
        questions: JSON.parse(questions),
        images,
      };
    },
);
