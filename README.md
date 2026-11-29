# TEST CUBE – palvelinpuoli (virtuaalikone)

TEST CUBE -testilaitteen tulosten vastaanotto ja tallennus koulun virtuaalikoneella
(Ubuntu). Laitteen oma ohjelma on erillisessä Arduino-projektissa.

```
TEST CUBE --MQTT--> Mosquitto --> Python-vastaanotin --> mittaukset.db
                    (1883)                           \-> vikalokit.db
```

## Kansiot

| Kansio | Sisältö |
|---|---|
| `sql/` | Tietokantojen luontilauseet |

## Tietokannat

**mittaukset.db**
- `mittaukset` – yksi rivi jokaista lähetettyä tulosta kohden, yksityiskohdat JSON-kentässä `tiedot`. Säilytys noin 1 vuosi.
- `hylatyt` – tarkistuksen läpäisemättömät viestit molemmista aiheista. Säilytys 90 päivää.

**vikalokit.db**
- `viat` – laitteen vikalokin merkinnät. Säilytetään koko käyttöajan.
- `vikakoodit` – vikakoodien selitykset.

Aikaleimat ovat Suomen paikallista aikaa. Tarkista VM:n aikavyöhyke:
`timedatectl` (pitää olla `Europe/Helsinki`).

## Kantojen luonti

```bash
sqlite3 mittaukset.db < sql/mittaukset.sql
sqlite3 vikalokit.db  < sql/vikalokit.sql
```

Lauseet voi ajaa uudelleen ilman, että olemassa oleva data muuttuu.

## Rakenteen muuttaminen myöhemmin

Kannan versio on `PRAGMA user_version` -arvossa (nyt 1). Uusi kenttä lisätään
ilman kannan uudelleenluontia, esimerkiksi:

```sql
ALTER TABLE mittaukset ADD COLUMN kommentti TEXT;
PRAGMA user_version = 2;
```
