-- =====================================================================
-- TEST CUBE: mittaustulosten kanta (mittaukset.db)
-- Luonti:  sqlite3 mittaukset.db < mittaukset.sql
-- Voidaan ajaa uudelleen: olemassa olevaan kantaan ei tehdä muutoksia.
-- Kannan versio: PRAGMA user_version (1 = ensimmäinen rakenne)
-- =====================================================================

-- WAL: vastaanotin voi kirjoittaa samalla kun käyttöliittymä lukee
PRAGMA journal_mode = WAL;

-- ---------------------------------------------------------------------
-- Yksi rivi jokaista laitteelta tullutta (hyväksyttyä) tulosta kohden.
-- Mittauksen yksityiskohdat ovat JSON-sanakirjana kentässä tiedot:
--   analog:          {"pisteet": {"1": {"uin":500,"odotettu":1500,"mitattu":1510,"ok":true}, ... "5": {...}}}
--   tuuli, sade:     {"u_mv":4910, "leveys_us":3300, "hyvaksytyt":5, "kaikki":5}
--   sisa-/ulkokost.: {"u_mv":4910, "taajuudet": {"1": {"hz":6900,"ok":true}, "2": {...}, "3": {...}}}
-- Vastaanotin tarkistaa sanakirjan sisällön; kanta tarkistaa, että se on JSONia.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mittaukset (
  id            INTEGER PRIMARY KEY,
  vastaanotettu TEXT NOT NULL DEFAULT (datetime('now', 'localtime')),  -- 2026-11-29 14:05:12
  laite         TEXT NOT NULL,                                         -- TESTCUBE
  versio        TEXT NOT NULL,                                         -- 2.0
  ryhma         TEXT NOT NULL
                CHECK (ryhma GLOB '[0-9][0-9][A-D][0-9][0-9][0-9][0-9]'), -- 26A1234
  tyyppi        TEXT NOT NULL CHECK (tyyppi IN ('analog', 'digital')),
  mittaus       TEXT NOT NULL,
  tiedot        TEXT NOT NULL CHECK (json_valid(tiedot)),
  nro           INTEGER NOT NULL CHECK (nro BETWEEN 0 AND 4294967295),  -- laitteen antama lähetysnumero

  -- Uusintayritys (kuittaus katosi) lähettää saman ryhmän ja numeron:
  -- vastaanotin tunnistaa tuplan tästä ja kuittaa ok tallentamatta uudelleen.
  UNIQUE (ryhma, nro),

  -- mittauksen nimen pitää sopia tyyppiin
  CHECK (
       (tyyppi = 'analog'  AND mittaus IN ('lampotila', 'valo', 'tuulensuunta'))
    OR (tyyppi = 'digital' AND mittaus IN ('tuuli', 'sade', 'sisakosteus', 'ulkokosteus'))
  )
);

-- Haut ja vuoden säilytysajan siivous ajan mukaan, opettajien haut ryhmän mukaan
CREATE INDEX IF NOT EXISTS ix_mittaukset_aika  ON mittaukset (vastaanotettu);
CREATE INDEX IF NOT EXISTS ix_mittaukset_ryhma ON mittaukset (ryhma);

-- ---------------------------------------------------------------------
-- Viestit, jotka eivät läpäisseet vastaanottimen tarkistusta.
-- Yhteinen molemmille aiheille (testcube/tulos ja testcube/vikaloki).
-- Säilytysaika 90 päivää.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS hylatyt (
  id            INTEGER PRIMARY KEY,
  vastaanotettu TEXT NOT NULL DEFAULT (datetime('now', 'localtime')),
  aihe          TEXT NOT NULL,       -- MQTT-aihe
  sisalto       TEXT,                -- viesti sellaisenaan
  syy           TEXT NOT NULL        -- esim. 'ryhmatunnus vaaraa muotoa', 'tulos ei hyvaksytty'
);

CREATE INDEX IF NOT EXISTS ix_hylatyt_aika ON hylatyt (vastaanotettu);

PRAGMA user_version = 1;
