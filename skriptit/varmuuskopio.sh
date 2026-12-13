#!/usr/bin/env bash
# =====================================================================
# varmuuskopio.sh – TEST CUBE -tietokantojen varmuuskopio
# =====================================================================
# Tekee mittaukset.db:stä ja vikalokit.db:stä eheän kopion, tarkistaa
# kopiot ja pakkaa ne yhdeksi tiedostoksi ajajan kotikansioon:
#
#   ~/varmuuskopiot/testcube_2026-12-13_1430.tar.gz
#   ~/varmuuskopiot/testcube_2026-12-13_1430.tar.gz.sha256   (tarkistussumma)
#
# Kopio haetaan omalle koneelle scp:llä. Skripti tulostaa lopuksi
# valmiin komennon. VM:llä säilytetään vain muutama uusin kopio
# (oletus 3), vanhemmat poistetaan.
#
# Miksi ei vain cp? Vastaanotin voi kirjoittaa kantaan juuri kopioinnin
# aikana, jolloin cp voisi tuottaa rikkinäisen kopion. sqlite3:n
# .backup-komento tekee kopion niin, että se on aina eheä.
#
# Käyttö:
#   sudo ./varmuuskopio.sh          varmuuskopio, 3 uusinta säilytetään
#   sudo ./varmuuskopio.sh -s 5     varmuuskopio, 5 uusinta säilytetään
#   ./varmuuskopio.sh -h            ohje
#
# Paluuarvo:
#   0 = kopio tehty ja tarkistettu
#   1 = kopiointi epäonnistui
#   2 = väärä käyttö
#   130 = keskeytetty (Ctrl-C)

set -u

SKRIPTIKANSIO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=yhteiset.sh
source "$SKRIPTIKANSIO/yhteiset.sh"

SAILYTA=3            # montako uusinta kopiota jätetään VM:lle
tyokansio=""         # väliaikainen kansio, luodaan myöhemmin

ohje() {
  cat <<EOF
Käyttö: sudo $0 [-s N]

Tekee TEST CUBE -tietokannoista eheän varmuuskopion kansioon ~/varmuuskopiot.
  -s N   montako uusinta kopiota säilytetään VM:llä (1-20, oletus $SAILYTA)
  -h     tämä ohje

Paluuarvo: 0 = onnistui, 1 = epäonnistui, 2 = väärä käyttö, 130 = keskeytetty
EOF
}

# ===== KOMENTORIVIARGUMENTIT =====
# getopts on sisäänrakennettu komento valitsimien lukemiseen.
# "s:h" = valitsin -s ottaa arvon (kaksoispiste), -h ei ota.
# Arvo tulee muuttujaan $OPTARG.
while getopts ":s:h" valitsin; do
  case $valitsin in
    s)  SAILYTA="$OPTARG" ;;
    h)  ohje; exit 0 ;;
    :)  echo "Valitsin -$OPTARG tarvitsee arvon." >&2; exit 2 ;;
    \?) echo "Tuntematon valitsin: -$OPTARG" >&2; ohje >&2; exit 2 ;;
  esac
done
# Valitsimien jälkeen ei saa olla muita argumentteja
shift $(( OPTIND - 1 ))
if (( $# > 0 )); then
  echo "Ylimääräinen argumentti: $1" >&2
  exit 2
fi

if ! [[ $SAILYTA =~ ^[0-9]+$ ]] || (( 10#$SAILYTA < 1 || 10#$SAILYTA > 20 )); then
  echo "Virheellinen säilytysmäärä: '$SAILYTA' (sallittu 1-20)" >&2
  exit 2
fi
SAILYTA=$(( 10#$SAILYTA ))

vaadi_root -s "$SAILYTA"

# ===== KOHDEKANSIO =====
# sudo asettaa $SUDO_USER-ympäristömuuttujaan alkuperäisen käyttäjän,
# joten kopio menee sen käyttäjän kotiin, joka skriptin ajoi.
OMISTAJA="${SUDO_USER:-root}"
# getent hakee käyttäjän tiedot, cut poimii 6. kentän (kotikansio)
KOTI="$(getent passwd "$OMISTAJA" | cut -d: -f6)"
KOPIOKANSIO="$KOTI/varmuuskopiot"
LOKI="$KOPIOKANSIO/varmuuskopio.log"

# ===== FUNKTIOT =====

# Kirjoittaa viestin sekä näytölle että lokiin. tee = "T-liitin":
# syöte menee sekä näytölle että tiedostoon, -a lisää tiedoston loppuun.
loki() {
  echo "$(date '+%Y-%m-%d %H:%M:%S')  $*" | tee -a "$LOKI"
}

# Lopettaa virheeseen: viesti lokiin ja paluuarvo 1
epaonnistui() {
  loki "VIRHE: $*"
  loki "Varmuuskopio EPÄONNISTUI"
  exit 1
}

# Siivoaa väliaikaisen kansion. Ajetaan aina skriptin lopussa (trap EXIT),
# myös virheen tai keskeytyksen jälkeen.
siivoa() {
  if [[ -n $tyokansio && -d $tyokansio ]]; then
    rm -rf -- "$tyokansio"
  fi
}

# Kopioi kannan ($1) eheästi kansioon ($2) ja tarkistaa kopion.
# Paluuarvo 0 = kopio kunnossa.
kopioi_kanta() {
  local kanta="$1"
  local kohde="$2/$(basename "$kanta")"
  local tulos

  [[ -f $kanta ]] || { loki "Kanta puuttuu: $kanta"; return 1; }

  runuser -u "$PALVELU_KAYTTAJA" -- sqlite3 "$kanta" ".backup '$kohde'" || return 1

  # integrity_check tulostaa "ok", jos kopio on ehjä
  tulos=$(runuser -u "$PALVELU_KAYTTAJA" -- sqlite3 "$kohde" "PRAGMA integrity_check;")
  if [[ $tulos != "ok" ]]; then
    loki "Kopion tarkistus epäonnistui: $(basename "$kanta"): $tulos"
    return 1
  fi
  loki "  $(basename "$kanta") kopioitu ja tarkistettu"
  return 0
}

# ===== SIGNAALIT =====
# trap määrää, mitä tehdään, kun skripti päättyy (EXIT) tai käyttäjä
# painaa Ctrl-C (INT). Keskeytyksessä ei jää puolivalmiita tiedostoja.
trap siivoa EXIT
trap 'echo; loki "Keskeytetty (Ctrl-C), kopiota ei tehty"; exit 130' INT

# ===== PÄÄOHJELMA =====
# install -d luo kansion ja asettaa omistajan ja oikeudet yhdellä komennolla.
# 700 = vain omistaja pääsee kansioon, koska kopiot sisältävät ryhmätunnuksia.
install -d -o "$OMISTAJA" -g "$OMISTAJA" -m 700 "$KOPIOKANSIO" \
  || { echo "Kansiota $KOPIOKANSIO ei voi luoda" >&2; exit 1; }

loki "Varmuuskopio alkaa ($(hostname))"

# mktemp -d luo väliaikaisen kansion, jonka nimi on aina yksilöllinen
tyokansio="$(mktemp -d)" || epaonnistui "väliaikaista kansiota ei voi luoda"
chown "$PALVELU_KAYTTAJA" "$tyokansio"

kopioi_kanta "$MITTAUKSET_DB" "$tyokansio" || epaonnistui "mittaukset.db"
kopioi_kanta "$VIKALOKIT_DB"  "$tyokansio" || epaonnistui "vikalokit.db"

# Tietotiedosto kopion mukaan: milloin ja mistä kopio on tehty.
# Here-dokumentin sisällä $(...) ja muuttujat laajennetaan.
cat > "$tyokansio/tiedot.txt" <<EOF
TEST CUBE -varmuuskopio
Tehty:       $(date '+%d.%m.%Y %H:%M:%S')
Kone:        $(hostname)
Tekijä:      $OMISTAJA
Mittauksia:  $(kysely "$MITTAUKSET_DB" "SELECT count(*) FROM mittaukset;")
Hylättyjä:   $(kysely "$MITTAUKSET_DB" "SELECT count(*) FROM hylatyt;")
Vikoja:      $(kysely "$VIKALOKIT_DB" "SELECT count(*) FROM viat;")
Rakenne:     mittaukset v$(kysely "$MITTAUKSET_DB" "PRAGMA user_version;"), vikalokit v$(kysely "$VIKALOKIT_DB" "PRAGMA user_version;")
EOF

# Pakkaus: tar kokoaa tiedostot yhteen, -z pakkaa gzipillä.
# -C vaihtaa kansioon ennen pakkaamista, jolloin paketissa ei ole polkuja.
NIMI="testcube_$(date '+%Y-%m-%d_%H%M').tar.gz"
PAKETTI="$KOPIOKANSIO/$NIMI"
tar -czf "$PAKETTI" -C "$tyokansio" mittaukset.db vikalokit.db tiedot.txt \
  || epaonnistui "pakkaus"

# Tarkistussumma: omalla koneella voi varmistaa, ettei tiedosto muuttunut
# siirrossa. Ajetaan kopiokansiossa, jotta summatiedostossa on vain nimi.
( cd "$KOPIOKANSIO" && sha256sum "$NIMI" > "$NIMI.sha256" ) \
  || epaonnistui "tarkistussumma"

chown "$OMISTAJA:$OMISTAJA" "$PAKETTI" "$PAKETTI.sha256" "$LOKI"
chmod 600 "$PAKETTI" "$PAKETTI.sha256"

loki "Valmis: $NIMI ($(du -h "$PAKETTI" | cut -f1))"

# ===== VANHOJEN KOPIOIDEN POISTO =====
# Polkunimen laajennos: testcube_*.tar.gz vastaa kaikkia kopioita.
# nullglob: jos yhtään ei löydy, lista on tyhjä eikä kirjaimellinen "*".
shopt -s nullglob
kopiot=( "$KOPIOKANSIO"/testcube_*.tar.gz )
shopt -u nullglob

# Nimet alkavat päivämäärällä muodossa vvvv-kk-pp, joten aakkosjärjestys
# on myös aikajärjestys. Taulukko on valmiiksi järjestetty (bash lajittelee
# laajennoksen tulokset), joten vanhimmat ovat alussa.
poistettavia=$(( ${#kopiot[@]} - SAILYTA ))
for (( i = 0; i < poistettavia; i++ )); do
  rm -f -- "${kopiot[i]}" "${kopiot[i]}.sha256"
  loki "  poistettu vanha kopio $(basename "${kopiot[i]}")"
done

# ===== HAKUOHJE =====
# hostname -I listaa koneen IP-osoitteet, awk poimii ensimmäisen
IP="$(hostname -I | awk '{print $1}')"
echo
echo "VM:llä säilytetään $SAILYTA uusinta kopiota. Hae kopio omalle koneellesi:"
echo "  scp $OMISTAJA@$IP:varmuuskopiot/$NIMI ."
echo "  scp $OMISTAJA@$IP:varmuuskopiot/$NIMI.sha256 ."
exit 0
