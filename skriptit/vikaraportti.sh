#!/usr/bin/env bash
# =====================================================================
# vikaraportti.sh – TEST CUBE -laitteen vikailmoitusten tarkastelu
# =====================================================================
# Laite lähettää omista vioistaan (esim. E101 jumittui, E201 ei verkkoa)
# merkinnän palvelimelle, ja ne tallentuvat vikalokit.db:hen. Tällä
# skriptillä ylläpitäjä tarkastelee niitä valikon kautta:
#
#   1) Viimeisimmät viat
#   2) Viat viimeisen N vuorokauden ajalta
#   3) Yhteenveto vikakoodeittain (pylväät)
#   4) Vikakoodien selitykset
#   5) Lopeta
#
# Käyttö:
#   sudo ./vikaraportti.sh       valikko
#   sudo ./vikaraportti.sh -r    pelkkä yhteenveto ilman valikkoa
#                                (esim. tulostettavaksi tiedostoon)
#   ./vikaraportti.sh -h         ohje
#
# Paluuarvo: 0 = onnistui, 1 = kantaa ei voi lukea, 2 = väärä käyttö
# Skripti vain lukee kantaa, se ei muuta mitään.

set -u

SKRIPTIKANSIO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=yhteiset.sh
source "$SKRIPTIKANSIO/yhteiset.sh"

PALKKI_MAX=40     # pisimmän pylvään leveys merkkeinä
VAIN_RAPORTTI=false
ALKUP_ARGS=("$@")

ohje() {
  cat <<EOF
Käyttö: sudo $0 [-r]

TEST CUBE -laitteen vikailmoitukset.
  (ei valitsinta)  valikko
  -r               tulosta vain yhteenveto vikakoodeittain
  -h               tämä ohje
EOF
}

while getopts ":rh" valitsin; do
  case $valitsin in
    r)  VAIN_RAPORTTI=true ;;
    h)  ohje; exit 0 ;;
    \?) echo "Tuntematon valitsin: -$OPTARG" >&2; ohje >&2; exit 2 ;;
  esac
done
shift $(( OPTIND - 1 ))
if (( $# > 0 )); then
  echo "Ylimääräinen argumentti: $1" >&2
  exit 2
fi

vaadi_root "${ALKUP_ARGS[@]}"

if [[ ! -f $VIKALOKIT_DB ]]; then
  echo "Kantaa $VIKALOKIT_DB ei ole." >&2
  exit 1
fi

# ===== APUFUNKTIOT =====

# Sekunnit ($1) muotoon h:mm:ss. Laite kertoo vian ajan sekunteina
# käynnistyksestä. % = jakojäännös, / = kokonaislukujako.
kesto() {
  local s=$1
  printf '%d:%02d:%02d' $(( s / 3600 )) $(( s % 3600 / 60 )) $(( s % 60 ))
}

# Kysyy luvun, kunnes käyttäjä antaa kelvollisen.
#   $1 = kysymys, $2 = oletusarvo, $3 = suurin sallittu
# Tulostaa luvun, joten kutsuja ottaa sen talteen: n=$(kysy_luku ...)
# read -p tulostaa kysymyksen stderr:iin, joten se näkyy näytöllä eikä
# sekoitu komennon korvauksella talteen otettavaan lukuun.
kysy_luku() {
  local kysymys="$1" oletus="$2" suurin="$3" vastaus=""
  # until toistaa, KUNNES ehto on tosi (while:n vastakohta)
  until [[ $vastaus =~ ^[0-9]+$ ]] && (( 10#$vastaus >= 1 && 10#$vastaus <= suurin )); do
    read -r -p "$kysymys (1-$suurin, oletus $oletus): " vastaus
    vastaus="${vastaus:-$oletus}"      # tyhjä Enter = oletusarvo
  done
  echo $(( 10#$vastaus ))
}

# Tulostaa vikarivit taulukkona. Syöte: kyselyn rivit, sarakkeet |-merkillä.
tulosta_viat() {
  local aika koodi selitys kaynnistys aika_s versio
  local rivit=0
  printf '  %-19s  %-5s %-28s %8s %9s  %s\n' \
         "Vastaanotettu" "Koodi" "Selitys" "Käynn.nro" "Ajassa" "Versio"
  while IFS='|' read -r aika koodi selitys kaynnistys aika_s versio; do
    printf '  %-19s  E%-4s %-28s %8s %9s  %s\n' \
           "$aika" "$koodi" "$selitys" "$kaynnistys" "$(kesto "$aika_s")" "$versio"
    rivit=$(( rivit + 1 ))
  done
  (( rivit == 0 )) && echo "  (ei vikoja)"
  return 0
}

# Kyselyn yhteinen osa: viat ja niiden selitykset
VIAT_SQL="SELECT v.vastaanotettu, v.koodi, coalesce(k.selitys_fi, '(tuntematon koodi)'),
                 v.kaynnistys, v.aika_s, v.versio
            FROM viat v LEFT JOIN vikakoodit k USING (koodi)"

# ===== VALIKON TOIMINNOT =====

viimeisimmat() {
  local n
  n=$(kysy_luku "Montako vikaa näytetään" 10 100)
  otsikko "$n viimeisintä vikaa"
  kysely "$VIKALOKIT_DB" "$VIAT_SQL ORDER BY v.vastaanotettu DESC, v.id DESC LIMIT $n;" | tulosta_viat
}

aikavali() {
  local paivat
  paivat=$(kysy_luku "Montako vuorokautta taaksepäin" 7 365)
  otsikko "Viat viimeisen $paivat vrk ajalta"
  kysely "$VIKALOKIT_DB" \
    "$VIAT_SQL WHERE v.vastaanotettu >= datetime('now','localtime','-$paivat days')
     ORDER BY v.vastaanotettu DESC, v.id DESC;" | tulosta_viat
}

yhteenveto() {
  otsikko "Yhteenveto vikakoodeittain"
  local koodi selitys maara viimeisin suurin palkki i
  local -a rivit                       # local -a = paikallinen taulukko

  # mapfile lukee kyselyn kaikki rivit taulukkoon, yksi rivi per alkio
  mapfile -t rivit < <(kysely "$VIKALOKIT_DB" \
    "SELECT v.koodi, coalesce(k.selitys_fi, '(tuntematon koodi)'), count(*), max(v.vastaanotettu)
       FROM viat v LEFT JOIN vikakoodit k USING (koodi)
      GROUP BY v.koodi ORDER BY count(*) DESC, v.koodi;")

  if (( ${#rivit[@]} == 0 )); then
    echo "  (ei vikoja)"
    return 0
  fi

  # Suurin määrä on ensimmäisellä rivillä (lajiteltu määrän mukaan).
  # _ = sarake, jota ei tarvita.
  IFS='|' read -r _ _ suurin _ <<< "${rivit[0]}"

  for rivi in "${rivit[@]}"; do
    IFS='|' read -r koodi selitys maara viimeisin <<< "$rivi"
    # Pylvään pituus suhteessa suurimpaan, vähintään 1 merkki
    palkki=$(( maara * PALKKI_MAX / suurin ))
    (( palkki < 1 )) && palkki=1

    printf '  E%-4s %-28s %5d  ' "$koodi" "$selitys" "$maara"
    # C-tyylinen for: alustus; ehto; askel
    for (( i = 0; i < palkki; i++ )); do
      printf '#'
    done
    printf '   (viimeksi %s)\n' "${viimeisin%% *}"   # %% * = vain päivämäärä
  done

  local yhteensa
  yhteensa=$(kysely "$VIKALOKIT_DB" "SELECT count(*) FROM viat;")
  echo
  echo "  Yhteensä $yhteensa vikailmoitusta, ${#rivit[@]} eri vikakoodia."
}

selitykset() {
  otsikko "Vikakoodit"
  local koodi fi en
  while IFS='|' read -r koodi fi en; do
    printf '  E%-4s %-30s %s\n' "$koodi" "$fi" "$en"
  done < <(kysely "$VIKALOKIT_DB" "SELECT koodi, selitys_fi, selitys_en FROM vikakoodit ORDER BY koodi;")
}

# ===== PÄÄOHJELMA =====
if $VAIN_RAPORTTI; then
  echo "TEST CUBE – vikaraportti $(date '+%d.%m.%Y %H:%M')"
  yhteenveto
  exit 0
fi

echo "${LIHAVA}TEST CUBE – laitteen vikailmoitukset${NORMAALI}"

VALINNAT=("Viimeisimmät viat" "Viat aikaväliltä" "Yhteenveto vikakoodeittain" \
          "Vikakoodien selitykset" "Lopeta")
PS3="Valitse 1-${#VALINNAT[@]}: "   # select-komennon kehote

# select tulostaa numeroidun valikon ja lukee valinnan. Valittu teksti
# tulee muuttujaan $valinta ja kirjoitettu numero muuttujaan $REPLY.
# Ulompi while näyttää valikon uudelleen jokaisen toiminnon jälkeen.
while true; do
  echo
  tehty=false
  # shellcheck disable=SC2034  # $valinta: käytetään numeroa ($REPLY)
  select valinta in "${VALINNAT[@]}"; do
    case $REPLY in
      1) viimeisimmat ;;
      2) aikavali ;;
      3) yhteenveto ;;
      4) selitykset ;;
      5) echo "Lopetetaan."; exit 0 ;;
      *) echo "Valitse numero 1-${#VALINNAT[@]}."; continue ;;
    esac
    tehty=true
    break        # toiminto tehty: takaisin ulompaan silmukkaan, valikko uudelleen
  done
  # Jos select päättyi ilman toimintoa, syöte loppui (Ctrl-D): lopetetaan
  $tehty || { echo; exit 0; }
done
