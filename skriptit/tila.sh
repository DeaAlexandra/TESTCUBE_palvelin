#!/usr/bin/env bash
# =====================================================================
# tila.sh – TEST CUBE -palvelimen tilakatsaus
# =====================================================================
# Näyttää yhdellä silmäyksellä, onko palvelin kunnossa:
#   - ovatko Mosquitto ja vastaanotin käynnissä, kuunteleeko MQTT-portti
#   - tietokantojen koko ja rakenneversio
#   - mittausten määrä ja viimeisimmät mittaukset
#   - laitteen viimeisimmät viat
#   - levytila
#
# Käyttö:
#   sudo ./tila.sh        tilakatsaus, 5 viimeisintä mittausta
#   sudo ./tila.sh 10     tilakatsaus, 10 viimeisintä mittausta
#   sudo ./tila.sh 0      ilman mittauslistaa
#   ./tila.sh -h          ohje
#
# Paluuarvo (exit status):
#   0 = kaikki kunnossa
#   1 = löytyi vikoja tai huomautuksia
#   2 = väärä käyttö (virheellinen argumentti)
#
# Skripti vain lukee tietoja, se ei muuta mitään.

set -u   # viittaus asettamattomaan muuttujaan on virhe (kirjoitusvirheet kiinni)

# Skriptin oma kansio, jotta yhteiset.sh löytyy mistä tahansa ajettaessa.
# $(...) = komennon korvaus: komennon tuloste sijoitetaan muuttujaan.
SKRIPTIKANSIO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=yhteiset.sh
source "$SKRIPTIKANSIO/yhteiset.sh"

LEVY_RAJA=80      # %: tätä täydempi levy antaa huomautuksen
OLETUS_MAARA=5    # montako viimeisintä mittausta näytetään
ongelmia=0        # löytyneiden vikojen ja huomautusten määrä

# ===== OHJE =====
# Here-dokumentti (<<EOF): rivit EOF:iin asti annetaan cat-komennon syötteeksi.
ohje() {
  cat <<EOF
Käyttö: sudo $0 [N]

Näyttää TEST CUBE -palvelimen tilan.
  N    montako viimeisintä mittausta näytetään (0-50, oletus $OLETUS_MAARA)
  -h   tämä ohje

Paluuarvo: 0 = kunnossa, 1 = vikoja tai huomautuksia, 2 = väärä käyttö
EOF
}

# ===== KOMENTORIVIARGUMENTIT =====
# $# = argumenttien määrä, $1 = ensimmäinen argumentti.
# ${1:-} = $1, tai tyhjä jos argumenttia ei annettu (set -u ei valita).
case "${1:-}" in
  -h|--help)
    ohje
    exit 0
    ;;
esac

if (( $# > 1 )); then
  echo "Liikaa argumentteja." >&2
  ohje >&2
  exit 2
fi

# ${1:-5}: jos argumenttia ei annettu, käytetään oletusarvoa
maara="${1:-$OLETUS_MAARA}"

# Säännöllinen lauseke: vain numeroita, vähintään yksi
if ! [[ $maara =~ ^[0-9]+$ ]]; then
  echo "Virheellinen määrä: '$maara' (sallittu 0-50)" >&2
  exit 2
fi
# 10#: luku tulkitaan kymmenjärjestelmässä. Ilman tätä etunolla (esim. 08)
# tarkoittaisi bashissa oktaalilukua ja antaisi virheen.
maara=$(( 10#$maara ))
if (( maara > 50 )); then
  echo "Virheellinen määrä: '$maara' (sallittu 0-50)" >&2
  exit 2
fi

vaadi_root "$@"

# ===== FUNKTIOT =====

# Kasvattaa ongelmalaskuria. $(( )) = aritmeettinen laajennos.
lisaa_ongelma() {
  ongelmia=$(( ongelmia + 1 ))
}

# Palauttaa paluuarvon 0, jos palvelu ($1) on käynnissä, muuten muun kuin 0.
# Funktion paluuarvo on sen viimeisen komennon paluuarvo, tässä systemctl:n.
palvelu_kaynnissa() {
  systemctl is-active --quiet "$1"
}

# Muuttaa tavumäärän ($1) luettavaan muotoon, esim. 28672 -> "28 kt".
koko_teksti() {
  local tavut=$1
  if (( tavut >= 1048576 )); then
    printf '%d,%d Mt' $(( tavut / 1048576 )) $(( tavut % 1048576 * 10 / 1048576 ))
  else
    printf '%d kt' $(( (tavut + 1023) / 1024 ))
  fi
}

tarkista_palvelut() {
  otsikko "Palvelut"
  local palvelu
  # for käy läpi taulukon kaikki alkiot: "${PALVELUT[@]}"
  for palvelu in "${PALVELUT[@]}"; do
    if palvelu_kaynnissa "$palvelu"; then
      ok "$palvelu käynnissä (automaattinen käynnistys: $(systemctl is-enabled "$palvelu"))"
    else
      virhe "$palvelu EI ole käynnissä"
      lisaa_ongelma
    fi
  done

  # Putki: ss listaa kuunneltavat portit, grep etsii MQTT-portin.
  # grep -q ei tulosta mitään, vain paluuarvo kertoo löytyikö.
  if ss -tln | grep -q ":$MQTT_PORTTI "; then
    ok "MQTT-portti $MQTT_PORTTI kuuntelee"
  else
    virhe "MQTT-portti $MQTT_PORTTI ei kuuntele"
    lisaa_ongelma
  fi
}

tarkista_kannat() {
  otsikko "Tietokannat ($KANTAKANSIO)"
  local kanta koko versio
  for kanta in "$MITTAUKSET_DB" "$VIKALOKIT_DB"; do
    # -f = tavallinen tiedosto on olemassa
    if [[ ! -f $kanta ]]; then
      virhe "$(basename "$kanta") puuttuu"
      lisaa_ongelma
      continue
    fi

    koko=$(stat -c %s "$kanta")
    # WAL-tilassa osa tiedoista voi olla vielä erillisessä -wal-tiedostossa
    if [[ -f ${kanta}-wal ]]; then
      koko=$(( koko + $(stat -c %s "${kanta}-wal") ))
    fi

    # 2>/dev/null: mahdollinen virheilmoitus heitetään pois, tyhjä tulos riittää tiedoksi
    versio=$(kysely "$kanta" "PRAGMA user_version;" 2>/dev/null)
    if [[ -z $versio ]]; then
      virhe "$(basename "$kanta") ei aukea luettavaksi"
      lisaa_ongelma
    else
      ok "$(basename "$kanta")  $(koko_teksti "$koko")  rakenneversio $versio"
    fi
  done
}

tarkista_mittaukset() {
  otsikko "Mittaukset"
  [[ -f $MITTAUKSET_DB ]] || { echo "  (kanta puuttuu)"; return; }

  local yhteensa tanaan hylatyt
  yhteensa=$(kysely "$MITTAUKSET_DB" "SELECT count(*) FROM mittaukset;")
  tanaan=$(kysely "$MITTAUKSET_DB" \
    "SELECT count(*) FROM mittaukset WHERE vastaanotettu >= date('now','localtime');")
  hylatyt=$(kysely "$MITTAUKSET_DB" \
    "SELECT count(*) FROM hylatyt WHERE vastaanotettu >= datetime('now','localtime','-7 days');")

  echo "  Tallennettuja yhteensä: ${yhteensa:-?}   tänään: ${tanaan:-?}"
  echo "  Hylättyjä viestejä 7 vrk: ${hylatyt:-?}"

  (( maara == 0 )) && return

  echo
  echo "  $maara viimeisintä mittausta:"
  local aika ryhma tyyppi mittaus
  local rivit=0
  # while read lukee kyselyn tuloksen rivi kerrallaan. IFS='|' jakaa rivin
  # sarakkeisiin sqlite3:n erotinmerkin kohdalta.
  # < <(...) = prosessin korvaus: komennon tuloste silmukan syötteeksi.
  while IFS='|' read -r aika ryhma tyyppi mittaus; do
    printf '    %s  %s  %-8s %s\n' "$aika" "$ryhma" "$tyyppi" "$mittaus"
    rivit=$(( rivit + 1 ))
  done < <(kysely "$MITTAUKSET_DB" \
    "SELECT vastaanotettu, ryhma, tyyppi, mittaus FROM mittaukset ORDER BY id DESC LIMIT $maara;")

  (( rivit == 0 )) && echo "    (ei mittauksia)"
}

tarkista_viat() {
  otsikko "Laitteen viat"
  [[ -f $VIKALOKIT_DB ]] || { echo "  (kanta puuttuu)"; return; }

  local viikossa viimeisin
  viikossa=$(kysely "$VIKALOKIT_DB" \
    "SELECT count(*) FROM viat WHERE vastaanotettu >= datetime('now','localtime','-7 days');")
  # || = SQL:n merkkijonojen yhdistäminen. LEFT JOIN hakee vikakoodin selityksen.
  viimeisin=$(kysely "$VIKALOKIT_DB" \
    "SELECT v.vastaanotettu || '  E' || v.koodi || '  ' || coalesce(k.selitys_fi, '?')
       FROM viat v LEFT JOIN vikakoodit k USING (koodi)
      ORDER BY v.id DESC LIMIT 1;")

  if (( ${viikossa:-0} > 0 )); then
    varoitus "$viikossa vikailmoitusta viimeisen 7 vrk aikana"
    lisaa_ongelma
  else
    ok "Ei vikailmoituksia viimeisen 7 vrk aikana"
  fi
  echo "  Viimeisin: ${viimeisin:-ei yhtään}"
}

tarkista_levy() {
  otsikko "Levytila"
  local kaytto vapaa
  # Putki: df tulostaa otsikkorivin ja arvorivin, tail ottaa viimeisen
  # rivin ja tr poistaa kaiken paitsi numerot ("  37%" -> "37").
  kaytto=$(df --output=pcent "$KANTAKANSIO" | tail -n 1 | tr -dc '0-9')
  vapaa=$(df -h --output=avail "$KANTAKANSIO" | tail -n 1 | tr -d ' ')

  if (( kaytto >= LEVY_RAJA )); then
    varoitus "Levy ${kaytto} % täynnä (raja $LEVY_RAJA %), vapaana $vapaa"
    lisaa_ongelma
  else
    ok "Levy ${kaytto} % käytössä, vapaana $vapaa"
  fi
}

# ===== PÄÄOHJELMA =====
echo "${LIHAVA}TEST CUBE – palvelimen tila${NORMAALI}"
echo "$(hostname)   $(date '+%d.%m.%Y %H:%M')   $(uptime -p)"

tarkista_palvelut
tarkista_kannat
tarkista_mittaukset
tarkista_viat
tarkista_levy

otsikko "Yhteenveto"
if (( ongelmia == 0 )); then
  ok "Kaikki kunnossa"
  exit 0
else
  virhe "Vikoja tai huomautuksia: $ongelmia"
  exit 1
fi
