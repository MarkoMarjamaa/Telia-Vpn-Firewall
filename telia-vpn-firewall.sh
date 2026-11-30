#!/bin/bash
# telia-vpn-firewall.sh
#
# Rajaa OpenVPN-portin vain valittujen AS-verkkojen
# IP-osoitteisiin nftablesilla. Koskee VAIN tätä yhtä porttia: kaikki muu
# liikenne (SSH, lähiverkko jne.) jatkaa kuten ennenkin.
#
# Käyttö (rootina):
#   sudo ./telia-vpn-firewall.sh             hae lista ja päivitä säännöt
#   sudo ./telia-vpn-firewall.sh --install   asenna + ajasta (käynnistys + viikoittain)
#   sudo ./telia-vpn-firewall.sh --status    näytä säännöt ja estettyjen pakettien määrä
#   sudo ./telia-vpn-firewall.sh --remove    poista rajaus (portti taas auki kaikille)
#   sudo ./telia-vpn-firewall.sh --uninstall poista rajaus ja ajastus

set -euo pipefail

# ---- Asetukset -------------------------------------------------------------
PORT=1194          # OpenVPN-portti (katso 'port' palvelimen .conf-tiedostosta)
PROTO=udp          # udp tai tcp (katso 'proto' samasta tiedostosta)
ASNS="1759"        # sallitut AS-numerot välilyönnillä eroteltuina (1759 = Telia Finland)
ALLOW_LAN=1        # 1 = salli myös lähiverkon osoitteet (testaus kotona), 0 = älä
MIN_PREFIXES=20    # jos haku palauttaa tätä vähemmän IPv4-lohkoja, ei päivitetä
# ---------------------------------------------------------------------------

TABLE=telia_vpn
STATE_DIR=/var/lib/telia-vpn-firewall
CACHE="$STATE_DIR/ruleset.nft"
INSTALL_PATH=/usr/local/sbin/telia-vpn-firewall.sh
UNIT=telia-vpn-firewall

die() { echo "VIRHE: $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Aja rootina: sudo $0 $*"
command -v nft >/dev/null     || die "nft puuttuu. Asenna: sudo apt install nftables"
command -v python3 >/dev/null || die "python3 puuttuu. Asenna: sudo apt install python3"
[[ $PROTO == udp || $PROTO == tcp ]] || die "PROTO pitää olla udp tai tcp"

case "${1:-}" in
  --status)
    nft -t list table inet "$TABLE" 2>/dev/null || echo "Rajaus ei ole käytössä."
    exit 0 ;;
  --remove)
    nft delete table inet "$TABLE" 2>/dev/null && echo "Rajaus poistettu." || echo "Rajausta ei ollut."
    rm -f "$CACHE"
    exit 0 ;;
  --uninstall)
    systemctl disable --now "$UNIT.timer" 2>/dev/null || true
    rm -f "/etc/systemd/system/$UNIT.service" "/etc/systemd/system/$UNIT.timer"
    systemctl daemon-reload
    nft delete table inet "$TABLE" 2>/dev/null || true
    rm -rf "$STATE_DIR" "$INSTALL_PATH"
    echo "Poistettu kokonaan."
    exit 0 ;;
  --install)
    install -m 0755 "$(readlink -f "$0")" "$INSTALL_PATH"
    cat > "/etc/systemd/system/$UNIT.service" <<EOF
[Unit]
Description=Rajaa OpenVPN-portti Telian IP-osoitteisiin
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=$INSTALL_PATH
EOF
    cat > "/etc/systemd/system/$UNIT.timer" <<EOF
[Unit]
Description=Päivitä Telian IP-lista käynnistyksessä ja viikoittain

[Timer]
OnBootSec=30s
OnCalendar=weekly
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
    systemctl enable --now "$UNIT.timer"
    echo "Asennettu: $INSTALL_PATH"
    echo "Ajetaan nyt ensimmäisen kerran..."
    exec "$INSTALL_PATH" ;;
  "") ;;
  *) die "Tuntematon valitsin: $1" ;;
esac

mkdir -p "$STATE_DIR"
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

# Hae AS-verkkojen osoitelohkot RIPEstatista ja muodosta nftables-sääntötiedosto.
if python3 -I - "$ASNS" "$PORT" "$PROTO" "$TABLE" "$ALLOW_LAN" "$MIN_PREFIXES" > "$tmp" <<'PY'
import sys, json, ipaddress, urllib.request

asns, port, proto, table = sys.argv[1].split(), sys.argv[2], sys.argv[3], sys.argv[4]
allow_lan, min_prefixes = sys.argv[5] == "1", int(sys.argv[6])

v4 = []
for asn in asns:
    url = ("https://stat.ripe.net/data/announced-prefixes/data.json"
           f"?resource=AS{asn}&sourceapp=telia-vpn-firewall")
    try:
        with urllib.request.urlopen(url, timeout=30) as r:
            data = json.load(r)
    except Exception as e:
        sys.exit(f"Haku epäonnistui (AS{asn}): {e}")
    if data.get("status") != "ok":
        sys.exit(f"RIPEstat palautti virheen (AS{asn})")
    for p in data["data"]["prefixes"]:
        n = ipaddress.ip_network(p["prefix"], strict=False)
        if n.version == 4:
            v4.append(n)

n_v4_as = len(v4)
if n_v4_as < min_prefixes:
    sys.exit(f"Vain {n_v4_as} IPv4-lohkoa, epäilyttävän vähän – ei päivitetä.")

if allow_lan:
    v4 += [ipaddress.ip_network(x) for x in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]

v4 = list(ipaddress.collapse_addresses(v4))
body = ",\n      ".join(str(n) for n in v4)

# Vain IPv4: IPv6-yhteydet OpenVPN-porttiin estetään kokonaan.
print(f"""# Luotu: telia-vpn-firewall.sh  (AS {' '.join(asns)}; {len(v4)} IPv4-lohkoa)
table inet {table}
delete table inet {table}
table inet {table} {{
  set allow4 {{
    type ipv4_addr; flags interval;
    elements = {{
      {body}
    }}
  }}
  chain input {{
    type filter hook input priority filter - 10; policy accept;
    meta nfproto ipv4 {proto} dport {port} ip saddr != @allow4 counter drop
    meta nfproto ipv6 {proto} dport {port} counter drop
  }}
}}""")
print(f"Haettu {n_v4_as} IPv4-lohkoa; yhdistämisen jälkeen säännöissä {len(v4)} lohkoa", file=sys.stderr)
PY
then
  nft -c -f "$tmp" || die "Luotu sääntötiedosto ei kelpaa nftablesille: $tmp"
  nft -f "$tmp"
  cp "$tmp" "$CACHE"
  echo "OK: $PROTO-portti $PORT sallittu vain AS $ASNS -osoitteista$([[ $ALLOW_LAN == 1 ]] && echo ' ja lähiverkosta')."
else
  echo "Listan haku epäonnistui – nykyiset säännöt jätetään ennalleen." >&2
  # Esim. käynnistyksen yhteydessä verkko ei ehkä ole vielä ylhäällä:
  # ladataan viimeisin toimiva lista, jos rajaus ei ole vielä voimassa.
  if ! nft list table inet "$TABLE" >/dev/null 2>&1 && [[ -f $CACHE ]]; then
    nft -f "$CACHE" && echo "Ladattiin viimeisin tallennettu lista ($CACHE)." >&2
  fi
  exit 1
fi
