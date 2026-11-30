"""TEST CUBE -vastaanottimen automaattiset testit.

Ajo repon juuressa (läppärillä tai VM:llä, ei tarvitse MQTT:tä eikä VM:n kantoja):
    python3 -m unittest discover -s testit -v

Testit luovat kannat muistiin suoraan sql/-tiedostoista ja syöttävät
esimerkkiviestit (testit/viestit/) käsittelijälle. Tiedoston nimi kertoo
odotetun tuloksen: ok_* tallentuu, hylatty_* menee tauluun hylatyt.
Samat tiedostot voi lähettää VM:llä mosquitto_pub -f tiedosto.json.
"""

import json
import pathlib
import sqlite3
import sys
import unittest

JUURI = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(JUURI / "vastaanotin"))

import tarkistus                       # noqa: E402
from vastaanotin import Kasittelija    # noqa: E402

VIESTIT = JUURI / "testit" / "viestit"


def kanta(nimi):
    yhteys = sqlite3.connect(":memory:")
    yhteys.executescript((JUURI / "sql" / f"{nimi}.sql").read_text(encoding="utf-8"))
    return yhteys


def viesti(aihe, nimi):
    return (VIESTIT / aihe / nimi).read_bytes()


class EsimerkkiviestitTesti(unittest.TestCase):
    """Jokainen esimerkkiviesti käyttäytyy nimensä mukaisesti."""

    def setUp(self):
        self.m = kanta("mittaukset")
        self.v = kanta("vikalokit")
        self.k = Kasittelija(self.m, self.v)

    def _laske(self, kanta_, taulu):
        return kanta_.execute(f"SELECT count(*) FROM {taulu}").fetchone()[0]

    def test_kaikki_esimerkit(self):
        for aihe, kanta_, taulu in (("tulos", "m", "mittaukset"), ("vikaloki", "v", "viat")):
            for tiedosto in sorted((VIESTIT / aihe).glob("*.json")):
                with self.subTest(viesti=f"{aihe}/{tiedosto.name}"):
                    yhteys = getattr(self, kanta_)
                    ennen = self._laske(yhteys, taulu)
                    hylatyt_ennen = self._laske(self.m, "hylatyt")
                    kuittaus = self.k.kasittele(f"testcube/{aihe}", tiedosto.read_bytes())
                    if tiedosto.name.startswith("ok_"):
                        self.assertEqual(self._laske(yhteys, taulu), ennen + 1)
                        self.assertTrue(kuittaus["ok"])
                    else:
                        self.assertEqual(self._laske(yhteys, taulu), ennen)
                        self.assertEqual(self._laske(self.m, "hylatyt"), hylatyt_ennen + 1)
                        if kuittaus is not None:
                            self.assertFalse(kuittaus["ok"])


class TulosTesti(unittest.TestCase):

    def setUp(self):
        self.m = kanta("mittaukset")
        self.k = Kasittelija(self.m, kanta("vikalokit"))

    def test_pisteet_tallentuvat_sanakirjana(self):
        kuittaus = self.k.kasittele("testcube/tulos", viesti("tulos", "ok_analog_lampotila.json"))
        self.assertEqual(kuittaus, {"aihe": "tulos", "nro": 1001, "ok": True, "id": 1})
        tiedot = json.loads(self.m.execute("SELECT tiedot FROM mittaukset").fetchone()[0])
        self.assertEqual(sorted(tiedot["pisteet"]), ["1", "2", "3", "4", "5"])
        self.assertEqual(tiedot["pisteet"]["3"]["mitattu"], 2712)
        # sama haku suoraan SQL:llä
        arvo = self.m.execute(
            """SELECT json_extract(tiedot, '$.pisteet."3".mitattu') FROM mittaukset""").fetchone()[0]
        self.assertEqual(arvo, 2712)

    def test_kosteuden_taajuudet_sanakirjana(self):
        self.k.kasittele("testcube/tulos", viesti("tulos", "ok_digital_sisakosteus.json"))
        tiedot = json.loads(self.m.execute("SELECT tiedot FROM mittaukset").fetchone()[0])
        self.assertEqual(tiedot["u_mv"], 4910)
        self.assertEqual(tiedot["taajuudet"]["2"], {"hz": 7400, "ok": True})

    def test_tupla_kuitataan_mutta_ei_tallenneta(self):
        raaka = viesti("tulos", "ok_digital_tuuli.json")
        eka = self.k.kasittele("testcube/tulos", raaka)
        toka = self.k.kasittele("testcube/tulos", raaka)
        self.assertEqual(eka, toka)
        self.assertTrue(toka["ok"])
        self.assertEqual(self.m.execute("SELECT count(*) FROM mittaukset").fetchone()[0], 1)

    def test_hylatyn_kuittauksessa_nro(self):
        kuittaus = self.k.kasittele("testcube/tulos", viesti("tulos", "hylatty_ei_hyvaksytty.json"))
        self.assertEqual(kuittaus, {"aihe": "tulos", "nro": 2002, "ok": False})
        syy = self.m.execute("SELECT syy FROM hylatyt").fetchone()[0]
        self.assertEqual(syy, "tulos ei hyvaksytty")

    def test_ilman_nroa_ei_kuittausta(self):
        self.assertIsNone(self.k.kasittele("testcube/tulos", viesti("tulos", "hylatty_nro_puuttuu.json")))
        self.assertIsNone(self.k.kasittele("testcube/tulos", viesti("tulos", "hylatty_ei_json.json")))

    def test_hylkayksen_syyt(self):
        odotetut = {
            "hylatty_ryhma_vaaraa_muotoa.json": "ryhmatunnus vaaraa muotoa",
            "hylatty_ylimaarainen_kentta.json": "tuntematon kentta: lisa",
            "hylatty_nelja_pistetta.json": "pisteet: 4 kpl, pitaa olla 5",
            "hylatty_vaara_mittaus.json": "tuntematon mittaus",
            "hylatty_teksti_luvun_paikalla.json": "ei kokonaisluku: u_mv",
            "hylatty_nro_puuttuu.json": "puuttuva kentta: nro",
            "hylatty_ei_json.json": "ei JSON",
        }
        for nimi, syy in odotetut.items():
            with self.subTest(nimi):
                with self.assertRaises(tarkistus.Hylatty) as h:
                    tarkistus.tarkista_tulos(tarkistus.lue_json(viesti("tulos", nimi)))
                self.assertEqual(h.exception.syy, syy)

    def test_true_ei_kelpaa_luvuksi(self):
        data = json.loads(viesti("tulos", "ok_digital_tuuli.json"))
        data["kaikki"] = True
        with self.assertRaises(tarkistus.Hylatty):
            tarkistus.tarkista_tulos(data)

    def test_liian_suuri_viesti(self):
        with self.assertRaises(tarkistus.Hylatty):
            tarkistus.lue_json(b"{" + b" " * 3000 + b"}")

    def test_tuntematon_aihe(self):
        self.assertIsNone(self.k.kasittele("testcube/muu", b"{}"))
        self.assertEqual(self.m.execute("SELECT syy FROM hylatyt").fetchone()[0], "tuntematon aihe")


class VikalokiTesti(unittest.TestCase):

    def setUp(self):
        self.v = kanta("vikalokit")
        self.k = Kasittelija(kanta("mittaukset"), self.v)

    def test_kuittaus_ja_tupla(self):
        raaka = viesti("vikaloki", "ok_e101_jumittui.json")
        odotettu = {"aihe": "vikaloki", "kaynnistys": 12, "aika_s": 200, "koodi": 101, "ok": True}
        self.assertEqual(self.k.kasittele("testcube/vikaloki", raaka), odotettu)
        self.assertEqual(self.k.kasittele("testcube/vikaloki", raaka), odotettu)
        self.assertEqual(self.v.execute("SELECT count(*) FROM viat").fetchone()[0], 1)

    def test_valinnaiset_kentat_tyhjia(self):
        self.k.kasittele("testcube/vikaloki", viesti("vikaloki", "ok_e203_ilman_lisatietoja.json"))
        rivi = self.v.execute("SELECT vaihe, tila, lisatieto FROM viat").fetchone()
        self.assertEqual(rivi, (None, None, None))

    def test_vaara_koodi_kuitataan_hylatyksi(self):
        kuittaus = self.k.kasittele("testcube/vikaloki", viesti("vikaloki", "hylatty_koodi_vaara.json"))
        self.assertFalse(kuittaus["ok"])
        self.assertEqual(kuittaus["koodi"], 42)


class KantaTesti(unittest.TestCase):

    def test_puuttuvaa_kantaa_ei_luoda(self):
        import tempfile
        from vastaanotin import avaa_kanta
        with tempfile.TemporaryDirectory() as kansio:
            polku = pathlib.Path(kansio) / "ei_ole.db"
            with self.assertRaises(sqlite3.Error):
                avaa_kanta(polku)
            self.assertFalse(polku.exists())


if __name__ == "__main__":
    unittest.main()
