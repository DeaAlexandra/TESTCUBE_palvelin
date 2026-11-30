"""TEST CUBE: laitteelta tulevien MQTT-viestien tarkistus.

Tarkistus on tiukka rakenteen osalta: jokaisen pakollisen kentän pitää olla
olemassa, ylimääräisiä kenttiä ei sallita ja jokaisen arvon pitää olla oikeaa
tyyppiä. Mittausarvojen suuruutta EI tarkisteta, koska laite on jo
hyväksynyt tuloksen omilla raja-arvoillaan.

Kelpaamaton viesti nostaa poikkeuksen Hylatty, jonka syy tallennetaan
tauluun hylatyt. Tiedostossa ei ole MQTT- eikä tietokantakoodia, joten sen voi
testata missä tahansa (ks. testit/).
"""

import json
import re

MAKSIMIKOKO = 2048          # tavua; analoginen tulos on noin 400 tavua
LAITE = "TESTCUBE"
NRO_MAX = 2**32 - 1         # laitteen lähetysnumero on 32-bittinen

RYHMA_MUOTO = re.compile(r"[0-9]{2}[A-D][0-9]{4}")   # esim. 26A1234

MITTAUKSET = {
    "analog":  {"lampotila", "valo", "tuulensuunta"},
    "digital": {"tuuli", "sade", "sisakosteus", "ulkokosteus"},
}
PULSSIMITTAUKSET = {"tuuli", "sade"}
ANALOG_PISTEET = 5
KOSTEUS_TAAJUUDET = 3

TULOS_YHTEISET = ("laite", "versio", "ryhma", "tyyppi", "mittaus", "ok", "nro")
TULOS_LISAKENTAT = {
    "analog":  ("pisteet",),
    "pulssi":  ("u_mv", "leveys_us", "hyvaksytyt", "kaikki"),
    "kosteus": ("u_mv", "taajuudet"),
}
VIKA_PAKOLLISET = ("laite", "versio", "koodi", "kaynnistys", "aika_s")
VIKA_VALINNAISET = ("vaihe", "tila", "lisatieto")


class Hylatty(Exception):
    """Viesti ei kelpaa. syy = lyhyt selitys tauluun hylatyt."""

    @property
    def syy(self):
        return self.args[0]


# ===== Apufunktiot =====

def _on_kokonaisluku(arvo):
    # Pythonissa True/False ovat myös kokonaislukuja, joten ne suljetaan pois
    return isinstance(arvo, int) and not isinstance(arvo, bool)


def _kokonaisluku(arvo, nimi, pienin=None, suurin=None):
    if not _on_kokonaisluku(arvo):
        raise Hylatty(f"ei kokonaisluku: {nimi}")
    if (pienin is not None and arvo < pienin) or (suurin is not None and arvo > suurin):
        raise Hylatty(f"virheellinen arvo: {nimi}")
    return arvo


def _totuusarvo(arvo, nimi):
    if not isinstance(arvo, bool):
        raise Hylatty(f"ei true/false: {nimi}")
    return arvo


def _teksti(arvo, nimi, maksimipituus=20):
    if not isinstance(arvo, str) or not arvo or len(arvo) > maksimipituus:
        raise Hylatty(f"virheellinen teksti: {nimi}")
    return arvo


def _kentat(sanakirja, pakolliset, valinnaiset=(), missa=""):
    """Pakolliset kentät löytyvät eikä tuntemattomia kenttiä ole."""
    for kentta in pakolliset:
        if kentta not in sanakirja:
            raise Hylatty(f"puuttuva kentta: {missa}{kentta}")
    sallitut = set(pakolliset) | set(valinnaiset)
    for kentta in sanakirja:
        if kentta not in sallitut:
            raise Hylatty(f"tuntematon kentta: {missa}{kentta}")


def _lista(arvo, nimi, pituus):
    if not isinstance(arvo, list):
        raise Hylatty(f"ei lista: {nimi}")
    if len(arvo) != pituus:
        raise Hylatty(f"{nimi}: {len(arvo)} kpl, pitaa olla {pituus}")
    for i, alkio in enumerate(arvo):
        if not isinstance(alkio, dict):
            raise Hylatty(f"ei JSON-objekti: {nimi}[{i}]")
    return arvo


# ===== Viestin lukeminen =====

def lue_json(raaka):
    """MQTT-viestin tavut -> sanakirja."""
    if len(raaka) > MAKSIMIKOKO:
        raise Hylatty(f"liian suuri ({len(raaka)} tavua)")
    try:
        teksti = raaka.decode("utf-8")
    except UnicodeDecodeError:
        raise Hylatty("ei UTF-8-tekstia") from None
    try:
        data = json.loads(teksti)
    except json.JSONDecodeError:
        raise Hylatty("ei JSON") from None
    if not isinstance(data, dict):
        raise Hylatty("ei JSON-objekti")
    return data


# ===== Mittaustulos (testcube/tulos) =====

def poimi_nro(data):
    """Lähetysnumero hylätyn tuloksen kuittausta varten, tai None."""
    if isinstance(data, dict):
        nro = data.get("nro")
        if _on_kokonaisluku(nro) and 0 <= nro <= NRO_MAX:
            return nro
    return None


def tarkista_tulos(data):
    """Tarkistaa mittaustuloksen ja palauttaa tallennettavan rivin.

    Pisteiden ja taajuuksien listat muutetaan sanakirjoiksi, joiden avaimet
    ovat "1", "2", ... (tallennetaan kenttään tiedot).
    """
    for kentta in TULOS_YHTEISET:
        if kentta not in data:
            raise Hylatty(f"puuttuva kentta: {kentta}")

    if data["laite"] != LAITE:
        raise Hylatty("tuntematon laite")
    versio = _teksti(data["versio"], "versio")
    ryhma = data["ryhma"]
    if not isinstance(ryhma, str) or not RYHMA_MUOTO.fullmatch(ryhma):
        raise Hylatty("ryhmatunnus vaaraa muotoa")
    tyyppi = data["tyyppi"]
    if tyyppi not in MITTAUKSET:
        raise Hylatty("tuntematon tyyppi")
    mittaus = data["mittaus"]
    if mittaus not in MITTAUKSET[tyyppi]:
        raise Hylatty("tuntematon mittaus")
    ok = _totuusarvo(data["ok"], "ok")
    nro = _kokonaisluku(data["nro"], "nro", 0, NRO_MAX)

    if tyyppi == "analog":
        laji = "analog"
    elif mittaus in PULSSIMITTAUKSET:
        laji = "pulssi"
    else:
        laji = "kosteus"
    _kentat(data, TULOS_YHTEISET + TULOS_LISAKENTAT[laji])

    if laji == "analog":
        pisteet = {}
        for i, p in enumerate(_lista(data["pisteet"], "pisteet", ANALOG_PISTEET)):
            missa = f"pisteet[{i}]."
            _kentat(p, ("uin", "odotettu", "mitattu", "ok"), missa=missa)
            pisteet[str(i + 1)] = {
                "uin":      _kokonaisluku(p["uin"], missa + "uin"),
                "odotettu": _kokonaisluku(p["odotettu"], missa + "odotettu"),
                "mitattu":  _kokonaisluku(p["mitattu"], missa + "mitattu"),
                "ok":       _totuusarvo(p["ok"], missa + "ok"),
            }
        tiedot = {"pisteet": pisteet}

    elif laji == "pulssi":
        tiedot = {k: _kokonaisluku(data[k], k) for k in TULOS_LISAKENTAT["pulssi"]}

    else:
        taajuudet = {}
        for i, t in enumerate(_lista(data["taajuudet"], "taajuudet", KOSTEUS_TAAJUUDET)):
            missa = f"taajuudet[{i}]."
            _kentat(t, ("hz", "ok"), missa=missa)
            taajuudet[str(i + 1)] = {
                "hz": _kokonaisluku(t["hz"], missa + "hz"),
                "ok": _totuusarvo(t["ok"], missa + "ok"),
            }
        tiedot = {"u_mv": _kokonaisluku(data["u_mv"], "u_mv"), "taajuudet": taajuudet}

    # Laite lähettää vain hyväksyttyjä tuloksia; muu on laitteen vika
    if not ok:
        raise Hylatty("tulos ei hyvaksytty")

    return {
        "laite": LAITE,
        "versio": versio,
        "ryhma": ryhma,
        "tyyppi": tyyppi,
        "mittaus": mittaus,
        "nro": nro,
        "tiedot": json.dumps(tiedot, ensure_ascii=False, separators=(",", ":")),
    }


# ===== Vikalokin merkintä (testcube/vikaloki) =====

def poimi_vika_tunniste(data):
    """Merkinnän tunniste (kaynnistys, aika_s, koodi) kuittausta varten, tai None."""
    if isinstance(data, dict):
        tunniste = {k: data.get(k) for k in ("kaynnistys", "aika_s", "koodi")}
        if all(_on_kokonaisluku(v) for v in tunniste.values()):
            return tunniste
    return None


def tarkista_vikaloki(data):
    """Tarkistaa vikalokin merkinnän ja palauttaa tallennettavan rivin."""
    _kentat(data, VIKA_PAKOLLISET, VIKA_VALINNAISET)
    if data["laite"] != LAITE:
        raise Hylatty("tuntematon laite")

    rivi = {
        "laite": LAITE,
        "versio": _teksti(data["versio"], "versio"),
        "koodi": _kokonaisluku(data["koodi"], "koodi", 100, 999),
        "kaynnistys": _kokonaisluku(data["kaynnistys"], "kaynnistys", 0),
        "aika_s": _kokonaisluku(data["aika_s"], "aika_s", 0),
    }
    for kentta in VIKA_VALINNAISET:
        arvo = data.get(kentta)
        rivi[kentta] = None if arvo is None else _kokonaisluku(arvo, kentta)
    return rivi
