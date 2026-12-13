#!/usr/bin/env bash
# =====================================================================
# siivous.sh – vanhojen lokirivien poisto TEST CUBE -kannoista
# =====================================================================
# Poistaa rivit, jotka ovat vanhempia kuin säilytysaika (oletus 90 vrk):
#   - mittaukset.db / hylatyt         hylätyt MQTT-viestit
#   - kayttajat.db  / kirjautumiset   kirjautumisyritykset (kun kanta on
#                                     olemassa, eli selainkäyttöliittymän jälkeen)
#
# Itse mittauksia ja laitteen vikoja EI koskaan poisteta.
#
# Ennen poistoa skripti näyttää, montako riviä poistuisi, ja kysyy
# vahvistuksen. Ota varmuuskopio ennen ensimmäistä siivousta.
#
# Käyttö:
#   sudo ./siivous.sh              näytä määrät ja kysy vahvistus (90 vrk)
#   sudo ./siivous.sh -p 30        säilytysaika 30 vrk
#   sudo ./siivous.sh -k           kuiva-ajo: näytä määrät, älä poista
#   sudo ./siivous.sh -y           poista kysymättä (esim. ajastettuna)
#   ./siivous.sh -h                ohje
#
# Paluuarvo:
#   0 = onnistui (tai ei poistettavaa, tai käyttäjä perui)
#   1 = poisto epäonnistui
#   2 = väärä käyttö

set -u

SKRIPTIKANSIO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=yhteiset.sh
source "$SKRIPTIKANSIO/yhteiset.sh"

PAIVAT=90         # säilytysaika vuorokausina
KUIVA=false       # true = vain näytetään, ei poisteta
KYSY=true         # false = ei vahvistuskysymystä (-y)
ALKUP_ARGS=("$@") # alkuperäiset argumentit talteen (shift poistaa ne $@:sta)

# Siivottavat taulut. Jokainen alkio: kanta|taulu|aikasarake|kuvaus
# Nimet ovat tässä kiinteinä, käyttäjän syöte ei koskaan päädy SQL:n
# taulu- tai sarakenimiksi.
KOHTEET=(
  "$MITTAUKSET_DB|hylatyt|vastaanotettu|Hylätyt viestit"
  "$KAYTTAJAT_DB|kirjautumiset|aika|Kirjautumisyritykset"
)

ohje() {
  cat <<EOF
Käyttö: sudo $0 [-p PÄIVÄT] [-k] [-y]

Poistaa yli PÄIVÄT vuorokautta vanhat hylätyt viestit ja kirjautumisyritykset.
Mittauksia ja laitteen vikoja ei poisteta.
  -p N   säilytysaika vuorokausina (7-3650, oletus $PAIVAT)
  -k     kuiva-ajo: näytä poistettavien määrä, älä poista
  -y     poista kysymättä vahvistusta
  -h     tämä ohje

Paluuarvo: 0 = onnistui, 1 = poisto epäonnistui, 2 = väärä käyttö
EOF
}

# ===== KOMENTORIVIARGUMENTIT =====
while getopts ":p:kyh" valitsin; do
  case $valitsin in
    p)  PAIVAT="$OPTARG" ;;
    k)  KUIVA=true ;;
    y)  KYSY=false ;;
    h)  ohje; exit 0 ;;
    :)  echo "Valitsin -$OPTARG tarvitsee arvon." >&2; exit 2 ;;
    \?) echo "Tuntematon valitsin: -$OPTARG" >&2; ohje >&2; exit 2 ;;
  esac
done
shift $(( OPTIND - 1 ))
if (( $# > 0 )); then
  echo "Ylimääräinen argumentti: $1" >&2
  exit 2
fi

# Alaraja 7 vrk estää vahingossa tehdyn liian laajan poiston (esim. -p 0)
if ! [[ $PAIVAT =~ ^[0-9]+$ ]] || (( 10#$PAIVAT < 7 || 10#$PAIVAT > 3650 )); then
  echo "Virheellinen säilytysaika: '$PAIVAT' (sallittu 7-3650 vrk)" >&2
  exit 2
fi
PAIVAT=$(( 10#$PAIVAT ))

# Ilman päätettä (esim. ajastettuna) ei voi kysyä vahvistusta.
# Silloin vaaditaan -y tai -k, ettei skripti jää odottamaan vastausta.
if $KYSY && ! $KUIVA && [[ ! -t 0 ]]; then
  echo "Ei päätettä vahvistukselle: käytä valitsinta -y tai -k." >&2
  exit 2
fi

vaadi_root "${ALKUP_ARGS[@]}"

# ===== FUNKTIOT =====

# SQL-ehto "vanhempi kuin säilytysaika" annetulle aikasarakkeelle ($1).
# Aikaleimat ovat paikallista aikaa, joten verrataan paikalliseen aikaan.
vanha_ehto() {
  echo "$1 < datetime('now', 'localtime', '-$PAIVAT days')"
}

# Ajaa SQL:n kirjoitusoikeudella palvelun käyttäjänä (vrt. kysely, joka
# on vain luku). $1 = kanta, $2 = SQL.
muutos() {
  runuser -u "$PALVELU_KAYTTAJA" -- sqlite3 -batch -noheader "$1" "$2"
}

# ===== 1. LASKETAAN POISTETTAVAT =====
echo "${LIHAVA}TEST CUBE – siivous${NORMAALI}   säilytysaika $PAIVAT vrk" \
     "(poistetaan ennen $(date -d "-$PAIVAT days" '+%d.%m.%Y'))"
otsikko "Poistettavat rivit"

yhteensa=0
# Taulukko, johon kerätään kohteet, joissa on poistettavaa
poistettavat=()

for kohde in "${KOHTEET[@]}"; do
  # Jaetaan alkio |-merkin kohdalta neljään muuttujaan
  IFS='|' read -r kanta taulu sarake kuvaus <<< "$kohde"

  if [[ ! -f $kanta ]]; then
    echo "  $kuvaus: ohitetaan, kantaa $(basename "$kanta") ei ole vielä luotu"
    continue
  fi

  maara=$(kysely "$kanta" "SELECT count(*) FROM $taulu WHERE $(vanha_ehto "$sarake");")
  vanhin=$(kysely "$kanta" "SELECT min($sarake) FROM $taulu;")
  printf '  %-22s %6s poistettavaa   (vanhin rivi: %s)\n' \
         "$kuvaus:" "${maara:-?}" "${vanhin:-taulu tyhjä}"

  if [[ -z $maara ]]; then
    virhe "$kuvaus: kantaa ei voi lukea"
    exit 1
  fi
  if (( maara > 0 )); then
    yhteensa=$(( yhteensa + maara ))
    poistettavat+=("$kohde")      # += lisää alkion taulukon loppuun
  fi
done

# ===== 2. PÄÄTÖS =====
echo
if (( yhteensa == 0 )); then
  ok "Ei poistettavaa"
  exit 0
fi

if $KUIVA; then
  echo "Kuiva-ajo: $yhteensa riviä poistuisi, mitään ei poistettu."
  exit 0
fi

if $KYSY; then
  # read -p näyttää kehotteen ja lukee vastauksen muuttujaan
  read -r -p "Poistetaanko $yhteensa riviä? [k/E] " vastaus
  case "$vastaus" in
    k|K|kyllä|Kyllä) ;;                 # jatketaan
    *) echo "Peruttu, mitään ei poistettu."; exit 0 ;;
  esac
fi

# ===== 3. POISTO =====
otsikko "Poisto"
poistettu=0
for kohde in "${poistettavat[@]}"; do
  IFS='|' read -r kanta taulu sarake kuvaus <<< "$kohde"

  # changes() kertoo, montako riviä edellinen DELETE poisti
  if ! tulos=$(muutos "$kanta" "DELETE FROM $taulu WHERE $(vanha_ehto "$sarake"); SELECT changes();"); then
    virhe "$kuvaus: poisto epäonnistui"
    logger -t testcube-siivous "VIRHE: $taulu poisto epäonnistui"
    exit 1
  fi
  ok "$kuvaus: poistettu $tulos riviä"
  poistettu=$(( poistettu + tulos ))
done

# logger kirjoittaa järjestelmälokiin: näkyy komennolla
#   journalctl -t testcube-siivous
logger -t testcube-siivous "poistettu $poistettu riviä (säilytysaika $PAIVAT vrk, ajaja ${SUDO_USER:-root})"
echo
ok "Valmis: poistettu yhteensä $poistettu riviä"
exit 0
