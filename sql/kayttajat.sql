-- =====================================================================
-- TEST CUBE: selainkäyttöliittymän käyttäjät (kayttajat.db)
-- Luonti:  sqlite3 kayttajat.db < kayttajat.sql
-- Voidaan ajaa uudelleen: olemassa olevaan kantaan ei tehdä muutoksia.
-- Vain käyttöliittymä käyttää tätä kantaa; vastaanottimella ei ole pääsyä.
-- Opiskelijat eivät kirjaudu (haku tarkalla ryhmätunnuksella), joten
-- heistä ei tallenneta mitään.
-- Viiteavaimet toimivat vain, kun ohjelma ajaa jokaisessa yhteydessä
-- PRAGMA foreign_keys = ON;
-- Kannan versio: PRAGMA user_version (1 = ensimmäinen rakenne)
-- =====================================================================

PRAGMA journal_mode = WAL;

-- ---------------------------------------------------------------------
-- Opettajat ja ylläpitäjä. Tunnukset luodaan komentoriviltä,
-- käyttöliittymässä ei ole itserekisteröitymistä.
--   opettaja   = näkee mittaukset
--   yllapitaja = näkee lisäksi vikalokit ja hylätyt viestit
-- Salasanaa ei koskaan tallenneta sellaisenaan, vain tiiviste
-- (esim. argon2 tai bcrypt), jonka käyttöliittymän ohjelma laskee.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS kayttajat (
  id                   INTEGER PRIMARY KEY,
  tunnus               TEXT    NOT NULL UNIQUE COLLATE NOCASE
                       CHECK (length(tunnus) BETWEEN 3 AND 32),
  salasana_tiiviste    TEXT    NOT NULL,
  rooli                TEXT    NOT NULL CHECK (rooli IN ('opettaja', 'yllapitaja')),
  aktiivinen           INTEGER NOT NULL DEFAULT 1 CHECK (aktiivinen IN (0, 1)),
  luotu                TEXT    NOT NULL DEFAULT (datetime('now', 'localtime')),
  viimeksi_kirjautunut TEXT
);

-- ---------------------------------------------------------------------
-- Jokainen kirjautumisyritys, onnistunut ja epäonnistunut.
-- Käytetään salasanan arvailun huomaamiseen ja yritysten rajoittamiseen.
-- tunnus = kirjoitettu tunnus sellaisenaan (ei välttämättä olemassa),
-- kayttaja_id = tyhjä, jos tunnusta ei ole.
-- Sisältää IP-osoitteita -> säilytysaika 90 päivää (siivoa.sh).
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS kirjautumiset (
  id          INTEGER PRIMARY KEY,
  aika        TEXT    NOT NULL DEFAULT (datetime('now', 'localtime')),
  tunnus      TEXT    NOT NULL,
  kayttaja_id INTEGER REFERENCES kayttajat (id) ON DELETE SET NULL,
  onnistui    INTEGER NOT NULL CHECK (onnistui IN (0, 1)),
  ip          TEXT    NOT NULL
);

-- Siivous ajan mukaan; yritysten rajoitus IP-osoitteen ja tunnuksen mukaan
CREATE INDEX IF NOT EXISTS ix_kirjautumiset_aika   ON kirjautumiset (aika);
CREATE INDEX IF NOT EXISTS ix_kirjautumiset_ip     ON kirjautumiset (ip, aika);
CREATE INDEX IF NOT EXISTS ix_kirjautumiset_tunnus ON kirjautumiset (tunnus, aika);

PRAGMA user_version = 1;
