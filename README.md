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
| `vastaanotin/` | Python-vastaanotin: `tarkistus.py` (viestien tarkistus), `vastaanotin.py` (MQTT, tallennus, kuittaus), asetusesimerkki |
| `systemd/` | `testcube-vastaanotin.service` |
| `testit/` | automaattiset testit ja esimerkkiviestit (`ok_*` tallentuu, `hylatty_*` hylätään) |

Testit (eivät tarvitse MQTT:tä eivätkä VM:n kantoja):
```bash
python3 -m unittest discover -s testit -v
```

## Kuittaus laitteelle

Vastaanotin vastaa jokaiseen viestiin aiheeseen `testcube/kuittaus`:

| Tilanne | Kuittaus |
|---|---|
| Tulos tallentui (tai oli jo tallessa) | `{"aihe":"tulos","nro":7,"ok":true,"id":42}` |
| Tulos hylättiin | `{"aihe":"tulos","nro":7,"ok":false}` |
| Vikamerkintä tallentui | `{"aihe":"vikaloki","kaynnistys":12,"aika_s":200,"koodi":101,"ok":true}` |
| Ei kuittausta | tallennus ei onnistunut juuri nyt → laite yrittää uudelleen |

## Tietokannat

**mittaukset.db**
- `mittaukset` – yksi rivi jokaista lähetettyä tulosta kohden, yksityiskohdat JSON-kentässä `tiedot`. Kenttä `nro` estää tuplatallennuksen, kun laite yrittää lähetystä uudelleen. Säilytys noin 1 vuosi.
- `hylatyt` – tarkistuksen läpäisemättömät viestit molemmista aiheista. Säilytys 90 päivää.

**vikalokit.db**
- `viat` – laitteen vikalokin merkinnät. Säilytetään koko käyttöajan.
- `vikakoodit` – vikakoodien selitykset.

**kayttajat.db** (vain selainkäyttöliittymä)
- `kayttajat` – opettajat ja ylläpitäjä, salasanoista vain tiivisteet. Roolit `opettaja` ja `yllapitaja`.
- `kirjautumiset` – kaikki kirjautumisyritykset. Säilytys 90 päivää.

| Ohjelma | mittaukset.db | vikalokit.db | kayttajat.db |
|---|---|---|---|
| Vastaanotin | kirjoittaa | kirjoittaa | ei pääsyä |
| Käyttöliittymä | vain luku | vain luku | kirjoittaa |

Aikaleimat ovat Suomen paikallista aikaa. Tarkista VM:n aikavyöhyke:
`timedatectl` (pitää olla `Europe/Helsinki`).

## Kantojen luonti

```bash
sqlite3 mittaukset.db < sql/mittaukset.sql
sqlite3 vikalokit.db  < sql/vikalokit.sql
sqlite3 kayttajat.db  < sql/kayttajat.sql
```

Lauseet voi ajaa uudelleen ilman, että olemassa oleva data muuttuu.

## Rakenteen muuttaminen myöhemmin

Kannan versio on `PRAGMA user_version` -arvossa (nyt 1). Uusi kenttä lisätään
ilman kannan uudelleenluontia, esimerkiksi:

```sql
ALTER TABLE mittaukset ADD COLUMN kommentti TEXT;
PRAGMA user_version = 2;
```
