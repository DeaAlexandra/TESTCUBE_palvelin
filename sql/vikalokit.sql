-- =====================================================================
-- TEST CUBE: laitteen vikalokin kanta (vikalokit.db)
-- Luonti:  sqlite3 vikalokit.db < vikalokit.sql
-- Voidaan ajaa uudelleen: olemassa olevaan kantaan ei tehdä muutoksia.
-- Ei henkilötietoja (ei ryhmätunnusta) -> säilytetään koko VM:n käyttöajan.
-- Kannan versio: PRAGMA user_version (1 = ensimmäinen rakenne)
-- =====================================================================

PRAGMA journal_mode = WAL;

-- ---------------------------------------------------------------------
-- Laitteen EEPROM-vikalokista lähetetyt merkinnät.
-- Laite lähettää merkinnät jälkikäteen, kun verkko toimii, joten sama
-- merkintä voi tulla kahdesti: UNIQUE estää tuplat (vastaanotin tarkistaa
-- tuplan ensin ja kuittaa sen tallentamatta uudelleen).
-- koodilla ei ole viiteavainta vikakoodit-tauluun, jotta uuden
-- ohjelmaversion koodi tallentuu, vaikka selitystä ei vielä ole lisätty.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS viat (
  id            INTEGER PRIMARY KEY,
  vastaanotettu TEXT    NOT NULL DEFAULT (datetime('now', 'localtime')),
  laite         TEXT    NOT NULL,                              -- TESTCUBE
  versio        TEXT    NOT NULL,                              -- 2.0
  koodi         INTEGER NOT NULL CHECK (koodi BETWEEN 100 AND 999),  -- 101 = E101
  vaihe         INTEGER,                                       -- vaihemerkki (ks. käyttöohje)
  tila          INTEGER,                                       -- valikko / kanava
  lisatieto     INTEGER,                                       -- koodikohtainen, voi olla tyhjä
  kaynnistys    INTEGER NOT NULL CHECK (kaynnistys >= 0),      -- käynnistyksen järjestysnumero
  aika_s        INTEGER NOT NULL CHECK (aika_s >= 0),          -- sekuntia käynnistyksestä

  UNIQUE (laite, kaynnistys, aika_s, koodi)
);

CREATE INDEX IF NOT EXISTS ix_viat_aika  ON viat (vastaanotettu);
CREATE INDEX IF NOT EXISTS ix_viat_koodi ON viat (koodi);

-- ---------------------------------------------------------------------
-- Vikakoodien selitykset raportteja ja käyttöliittymää varten.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS vikakoodit (
  koodi      INTEGER PRIMARY KEY,
  selitys_fi TEXT NOT NULL,
  selitys_en TEXT NOT NULL
);

-- Alkuarvot (INSERT OR IGNORE: uudelleenajo ei kirjoita muokattuja yli)
INSERT OR IGNORE INTO vikakoodit (koodi, selitys_fi, selitys_en) VALUES
  (101, 'Ohjelma jumittui (watchdog)',      'Program froze (watchdog)'),
  (102, 'Jännitekatko (brown-out)',         'Supply voltage drop (brown-out)'),
  (103, 'Mittauksen aikakatkaisu',          'Measurement timeout'),
  (201, 'Ei IP-osoitetta (DHCP)',           'No IP address (DHCP)'),
  (202, 'Ei yhteyttä palvelimeen',          'No connection to server'),
  (203, 'Lähetys epäonnistui',              'Sending failed'),
  (204, 'Palvelin hylkäsi tuloksen',        'Server rejected the result');

PRAGMA user_version = 1;
