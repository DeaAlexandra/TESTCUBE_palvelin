# shellcheck shell=bash
# =====================================================================
# yhteiset.sh – TEST CUBE -palvelimen skriptien yhteiset asetukset
# =====================================================================
# Tätä tiedostoa ei ajeta itsenään. Muut skriptit lataavat sen
# sisäänrakennetulla source-komennolla, jolloin tämän tiedoston
# muuttujat ja funktiot ovat käytössä myös niissä:
#
#   source "$SKRIPTIKANSIO/yhteiset.sh"
#
# Näin polut ja asetukset ovat yhdessä paikassa: jos kanta siirtyy,
# muutetaan vain tätä tiedostoa.

# ===== ASETUKSET =====
KANTAKANSIO="/var/lib/testcube"
MITTAUKSET_DB="$KANTAKANSIO/mittaukset.db"
VIKALOKIT_DB="$KANTAKANSIO/vikalokit.db"
KAYTTAJAT_DB="$KANTAKANSIO/kayttajat.db"   # luodaan selainkäyttöliittymän yhteydessä

# Palvelun oma käyttäjä. Kantoja luetaan tällä käyttäjällä, jotta
# root ei vahingossa luo kantakansioon tiedostoja, joita palvelu ei
# sitten pysty käyttämään.
PALVELU_KAYTTAJA="testcube"

# Taulukko (array): valvottavat systemd-palvelut
PALVELUT=(mosquitto testcube-vastaanotin)

MQTT_PORTTI=1883

# ===== VÄRIT =====
# Värikoodit vain, jos tuloste menee päätteelle. Jos tuloste ohjataan
# tiedostoon tai putkeen (esim. ./tila.sh > tila.txt), värikoodit
# jäisivät tekstiin sotkuksi. Testi -t 1 = "onko tiedostokuvaaja 1
# (stdout) pääte".
if [[ -t 1 ]]; then
  VIHREA=$'\e[32m'
  KELTAINEN=$'\e[33m'
  PUNAINEN=$'\e[31m'
  LIHAVA=$'\e[1m'
  NORMAALI=$'\e[0m'
else
  VIHREA=""
  KELTAINEN=""
  PUNAINEN=""
  LIHAVA=""
  NORMAALI=""
fi

# ===== TULOSTUSFUNKTIOT =====
# "$*" = kaikki funktiolle annetut parametrit yhtenä merkkijonona
otsikko()  { printf '\n%s== %s ==%s\n' "$LIHAVA" "$*" "$NORMAALI"; }
ok()       { printf '  %s[ OK ]%s %s\n' "$VIHREA" "$NORMAALI" "$*"; }
varoitus() { printf '  %s[HUOM]%s %s\n' "$KELTAINEN" "$NORMAALI" "$*"; }
virhe()    { printf '  %s[VIKA]%s %s\n' "$PUNAINEN" "$NORMAALI" "$*"; }

# ===== APUFUNKTIOT =====

# Lopettaa skriptin, jos sitä ei ajettu pääkäyttäjänä (sudo).
# $EUID on bashin valmismuuttuja: käyttäjän numero, root = 0.
# $0 = ajettavan skriptin nimi.
vaadi_root() {
  if [[ $EUID -ne 0 ]]; then
    echo "Tämä skripti tarvitsee pääkäyttäjän oikeudet. Aja: sudo $0 $*" >&2
    exit 1
  fi
}

# Ajaa SQL-kyselyn kantaan vain lukuoikeudella palvelun käyttäjänä.
#   $1 = kannan polku
#   $2 = SQL-lause
# Tulostaa kyselyn tuloksen, sarakkeet erotettuna merkillä |.
# Paluuarvo on sqlite3:n paluuarvo (0 = onnistui).
kysely() {
  local kanta="$1"
  local sql="$2"
  runuser -u "$PALVELU_KAYTTAJA" -- sqlite3 -readonly -batch -noheader "$kanta" "$sql"
}
