#!/usr/bin/env python3
"""TEST CUBE: MQTT-vastaanotin.

Kuuntelee Mosquittoa (aiheet testcube/tulos ja testcube/vikaloki), tarkistaa
viestit (tarkistus.py), tallentaa ne SQLite-kantoihin ja lähettää laitteelle
kuittauksen aiheeseen testcube/kuittaus:

    tulos:    {"aihe":"tulos","nro":7,"ok":true,"id":42}
    vikaloki: {"aihe":"vikaloki","kaynnistys":12,"aika_s":200,"koodi":101,"ok":true}

ok:false = viesti hylättiin (syy taulussa hylatyt), uusi yritys ei auta.
Ei kuittausta = tallennus ei onnistunut juuri nyt (esim. kanta lukittu),
laite voi yrittää uudelleen. Sama tulos tai merkintä uudelleen -> kuitataan ok,
mutta ei tallenneta toista kertaa.

Käynnistys:  python3 vastaanotin.py [asetustiedosto]
            (oletus /etc/testcube/vastaanotin.conf)
VM:llä ohjelmaa ajaa systemd-palvelu testcube-vastaanotin, ja lokit näkyvät
komennolla journalctl -u testcube-vastaanotin.
"""

import configparser
import json
import logging
import signal
import sqlite3
import sys

import tarkistus
from tarkistus import Hylatty

AIHE_TULOS = "testcube/tulos"
AIHE_VIKALOKI = "testcube/vikaloki"
AIHE_KUITTAUS = "testcube/kuittaus"

KANNAN_VERSIO = 1                 # sql/*.sql: PRAGMA user_version
OLETUSASETUKSET = "/etc/testcube/vastaanotin.conf"
ASIAKAS_ID = "testcube-vastaanotin"

log = logging.getLogger("vastaanotin")


# ===== Tietokannat =====

def avaa_kanta(polku):
    """Avaa OLEMASSA OLEVAN kannan. mode=rw estää tyhjän kannan luomisen,
    jos polku on väärin; kannat luodaan vain sql/-tiedostoista."""
    yhteys = sqlite3.connect(f"file:{polku}?mode=rw", uri=True, timeout=5)
    versio = yhteys.execute("PRAGMA user_version").fetchone()[0]
    if versio != KANNAN_VERSIO:
        yhteys.close()
        raise sqlite3.DatabaseError(
            f"{polku}: kannan versio {versio}, ohjelma odottaa {KANNAN_VERSIO}")
    return yhteys


class Kasittelija:
    """Viestin käsittely ilman MQTT:tä: tarkistus, tallennus ja kuittaus.
    Testit käyttävät tätä suoraan muistissa olevilla kannoilla."""

    def __init__(self, mittaukset, vikalokit):
        self.mittaukset = mittaukset
        self.vikalokit = vikalokit

    def kasittele(self, aihe, raaka):
        """Palauttaa kuittauksen (sanakirja) tai None, jos kuittausta ei lähetetä."""
        if aihe == AIHE_TULOS:
            return self._tulos(raaka)
        if aihe == AIHE_VIKALOKI:
            return self._vikaloki(raaka)
        self._hylkaa(aihe, raaka, "tuntematon aihe")
        return None

    def _hylkaa(self, aihe, raaka, syy):
        sisalto = raaka[:4096].decode("utf-8", errors="replace")
        with self.mittaukset:
            self.mittaukset.execute(
                "INSERT INTO hylatyt (aihe, sisalto, syy) VALUES (?, ?, ?)",
                (aihe, sisalto, syy))
        log.warning("hylatty %s: %s", aihe, syy)

    # ----- testcube/tulos -----
    def _tulos(self, raaka):
        data = None
        try:
            data = tarkistus.lue_json(raaka)
            rivi = tarkistus.tarkista_tulos(data)
        except Hylatty as h:
            self._hylkaa(AIHE_TULOS, raaka, h.syy)
            return self._tulos_kuittaus(tarkistus.poimi_nro(data), False)

        nro = rivi["nro"]
        vanha = self.mittaukset.execute(
            "SELECT id FROM mittaukset WHERE ryhma = ? AND nro = ?",
            (rivi["ryhma"], nro)).fetchone()
        if vanha:
            log.info("tupla ohitettu: mittaus id=%d %s nro=%d", vanha[0], rivi["ryhma"], nro)
            return self._tulos_kuittaus(nro, True, vanha[0])

        try:
            with self.mittaukset:
                kursori = self.mittaukset.execute(
                    "INSERT INTO mittaukset (laite, versio, ryhma, tyyppi, mittaus, tiedot, nro) "
                    "VALUES (:laite, :versio, :ryhma, :tyyppi, :mittaus, :tiedot, :nro)", rivi)
        except sqlite3.IntegrityError as virhe:
            self._hylkaa(AIHE_TULOS, raaka, f"kanta hylkasi: {virhe}")
            return self._tulos_kuittaus(nro, False)

        log.info("tallennettu mittaus id=%d %s %s/%s",
                 kursori.lastrowid, rivi["ryhma"], rivi["tyyppi"], rivi["mittaus"])
        return self._tulos_kuittaus(nro, True, kursori.lastrowid)

    @staticmethod
    def _tulos_kuittaus(nro, ok, rivin_id=None):
        if nro is None:          # ilman numeroa laite ei tunnistaisi kuittausta
            return None
        kuittaus = {"aihe": "tulos", "nro": nro, "ok": ok}
        if rivin_id is not None:
            kuittaus["id"] = rivin_id
        return kuittaus

    # ----- testcube/vikaloki -----
    def _vikaloki(self, raaka):
        data = None
        try:
            data = tarkistus.lue_json(raaka)
            rivi = tarkistus.tarkista_vikaloki(data)
        except Hylatty as h:
            self._hylkaa(AIHE_VIKALOKI, raaka, h.syy)
            return self._vika_kuittaus(tarkistus.poimi_vika_tunniste(data), False)

        tunniste = {k: rivi[k] for k in ("kaynnistys", "aika_s", "koodi")}
        vanha = self.vikalokit.execute(
            "SELECT id FROM viat WHERE laite = ? AND kaynnistys = ? AND aika_s = ? AND koodi = ?",
            (rivi["laite"], rivi["kaynnistys"], rivi["aika_s"], rivi["koodi"])).fetchone()
        if vanha:
            log.info("tupla ohitettu: vika id=%d E%d", vanha[0], rivi["koodi"])
            return self._vika_kuittaus(tunniste, True)

        try:
            with self.vikalokit:
                kursori = self.vikalokit.execute(
                    "INSERT INTO viat (laite, versio, koodi, vaihe, tila, lisatieto, kaynnistys, aika_s) "
                    "VALUES (:laite, :versio, :koodi, :vaihe, :tila, :lisatieto, :kaynnistys, :aika_s)",
                    rivi)
        except sqlite3.IntegrityError as virhe:
            self._hylkaa(AIHE_VIKALOKI, raaka, f"kanta hylkasi: {virhe}")
            return self._vika_kuittaus(tunniste, False)

        log.info("tallennettu vika id=%d E%d kaynnistys=%d",
                 kursori.lastrowid, rivi["koodi"], rivi["kaynnistys"])
        return self._vika_kuittaus(tunniste, True)

    @staticmethod
    def _vika_kuittaus(tunniste, ok):
        if tunniste is None:
            return None
        return {"aihe": "vikaloki", **tunniste, "ok": ok}


# ===== Asetukset =====

def lue_asetukset(polku):
    # interpolation=None: salasanassa saa olla %-merkki
    asetukset = configparser.ConfigParser(interpolation=None)
    if not asetukset.read(polku, encoding="utf-8"):
        raise ValueError(f"asetustiedostoa ei voi lukea: {polku}")
    return {
        "osoite":     asetukset.get("mqtt", "osoite", fallback="localhost"),
        "portti":     asetukset.getint("mqtt", "portti", fallback=1883),
        "tunnus":     asetukset.get("mqtt", "tunnus"),
        "salasana":   asetukset.get("mqtt", "salasana"),
        "mittaukset": asetukset.get("kannat", "mittaukset"),
        "vikalokit":  asetukset.get("kannat", "vikalokit"),
    }


# ===== MQTT =====

def main():
    logging.basicConfig(level=logging.INFO, stream=sys.stdout,
                        format="%(levelname)s %(message)s")   # journald lisää ajan

    import paho.mqtt.client as mqtt   # vasta tässä: testit eivät tarvitse kirjastoa

    polku = sys.argv[1] if len(sys.argv) > 1 else OLETUSASETUKSET
    try:
        asetukset = lue_asetukset(polku)
        kasittelija = Kasittelija(avaa_kanta(asetukset["mittaukset"]),
                                avaa_kanta(asetukset["vikalokit"]))
    except (ValueError, configparser.Error, sqlite3.Error) as virhe:
        log.error("kaynnistys epaonnistui: %s", virhe)
        return 1

    # paho-mqtt 2.x vaatii API-version, 1.x ei tunne sitä
    if hasattr(mqtt, "CallbackAPIVersion"):
        asiakas = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2,
                            client_id=ASIAKAS_ID, clean_session=False)
    else:
        asiakas = mqtt.Client(client_id=ASIAKAS_ID, clean_session=False)
    asiakas.username_pw_set(asetukset["tunnus"], asetukset["salasana"])
    asiakas.reconnect_delay_set(min_delay=1, max_delay=60)

    def yhdistetty(client, userdata, flags, tulos, properties=None):
        if tulos != 0:
            log.error("Mosquitto hylkasi yhteyden: %s", tulos)
            return
        log.info("yhdistetty %s:%d", asetukset["osoite"], asetukset["portti"])
        # tilaus joka yhdistyksessä, jotta se palautuu katkoksen jälkeen
        client.subscribe([(AIHE_TULOS, 1), (AIHE_VIKALOKI, 1)])

    def katkaistu(client, userdata, *args):
        log.warning("yhteys Mosquittoon katkesi, yhdistetaan uudelleen")

    def viesti(client, userdata, msg):
        try:
            kuittaus = kasittelija.kasittele(msg.topic, msg.payload)
            if kuittaus is not None:
                client.publish(AIHE_KUITTAUS,
                               json.dumps(kuittaus, separators=(",", ":")), qos=1)
        except Exception:
            # Yksi viesti ei saa kaataa koko ohjelmaa. Kuittausta ei lähetetä,
            # joten laite voi yrittää uudelleen.
            log.exception("viestin kasittely epaonnistui (%s)", msg.topic)

    asiakas.on_connect = yhdistetty
    asiakas.on_disconnect = katkaistu
    asiakas.on_message = viesti

    # systemctl stop -> hallittu lopetus
    signal.signal(signal.SIGTERM, lambda *_: asiakas.disconnect())

    asiakas.connect_async(asetukset["osoite"], asetukset["portti"], keepalive=60)
    log.info("vastaanotin kaynnistyy")
    asiakas.loop_forever(retry_first_connection=True)
    log.info("vastaanotin pysahtyi")
    return 0


if __name__ == "__main__":
    sys.exit(main())
