#!/bin/bash
#
# cisco-endpoint-table.sh
# Build endpoint tables from one switch's collected baseline directory.
# Works on NX-OS and IOS/IOS-XE output; runs locally, sends nothing to the switch.
#
# Usage:
#   ./cisco-endpoint-table.sh [-n] [-a <arp_file>]... <switch_report_dir>
#   ./cisco-endpoint-table.sh --vlan-broadcasts ios|nxos <show_ip_interface_file>
#
# Options:
#   -n             Skip reverse DNS lookups of ARP IP addresses
#   -a <arp_file>  Extra ARP output to merge, e.g. from core switches (repeatable)
#
# Writes into <switch_report_dir>:
#   endpoints.txt / endpoints.csv     MAC, IP, DNS name, VLAN, SVI, Cisco port,
#                                     port mode, description, CDP/LLDP neighbor
#   trunk-macs.txt / trunk-macs.csv   every MAC/device learned on a trunk port
#   arp-dns.txt                       every ARP IP with its DNS name
#
# --vlan-broadcasts prints "<interface> <vrf> <broadcast>" for each up VLAN SVI
# address (prefix /30 or shorter), for use by the pre-change scripts.

set -u

# ---------------------------------------------------------------- broadcasts
if [ "${1:-}" = "--vlan-broadcasts" ]; then
    PLATFORM="${2:-}"
    FILE="${3:-}"
    [ -r "$FILE" ] || exit 0
    awk -v platform="$PLATFORM" '
    function bcast(ip, p,   o, n, size) {
        split(ip, o, ".")
        n = ((o[1] * 256 + o[2]) * 256 + o[3]) * 256 + o[4]
        size = 2 ^ (32 - p)
        n = int(n / size) * size + size - 1
        return int(n / 16777216) "." int(n / 65536) % 256 "." int(n / 256) % 256 "." n % 256
    }
    function emit(ip, p) {
        if (up && p + 0 > 0 && p + 0 <= 30) {
            if (platform == "nxos") print ifc, vrf, bcast(ip, p)
            else pend[++np] = bcast(ip, p)
        }
    }
    function flush(   i) {
        for (i = 1; i <= np; i++) print ifc, (vrf == "" ? "-" : vrf), pend[i]
        np = 0
    }
    platform == "nxos" && /IP Interface Status for VRF "/ {
        vrf = $0; sub(/^[^"]*"/, "", vrf); sub(/".*/, "", vrf); next
    }
    platform == "nxos" && /^[A-Za-z][^ ]*, Interface status:/ {
        ifc = $1; sub(/,$/, "", ifc)
        up = (ifc ~ /^[Vv]lan[0-9]+$/ && $0 ~ /protocol-up/); next
    }
    platform == "nxos" && /IP address: .*IP subnet: / {
        ip = $0; sub(/.*IP address: */, "", ip); sub(/[, ].*/, "", ip)
        p = $0; sub(/.*IP subnet: *[0-9.]*\//, "", p); sub(/[^0-9].*/, "", p)
        emit(ip, p); next
    }
    platform != "nxos" && /^[A-Za-z].* is .*line protocol is/ {
        flush(); ifc = $1; vrf = ""
        up = (ifc ~ /^[Vv]lan[0-9]+$/ && $0 ~ /is up, line protocol is up/); next
    }
    platform != "nxos" && /VPN Routing\/Forwarding "/ {
        vrf = $0; sub(/^[^"]*"/, "", vrf); sub(/".*/, "", vrf); next
    }
    platform != "nxos" && /(Internet address is|Secondary address) [0-9.]+\/[0-9]+/ {
        a = $0; sub(/.* address (is )?/, "", a); split(a, x, "/")
        emit(x[1], x[2] + 0); next
    }
    END { if (platform != "nxos") flush() }
    ' "$FILE"
    exit 0
fi

# ---------------------------------------------------------------- tables
DO_DNS=1
EXTRA_ARP=()
while getopts ":na:" opt; do
    case "$opt" in
        n) DO_DNS=0 ;;
        a) EXTRA_ARP+=("$OPTARG") ;;
        *) sed -n '3,23p' "$0" >&2; exit 1 ;;
    esac
done
shift $((OPTIND - 1))
DIR="${1:-}"
if [ -z "$DIR" ] || [ ! -d "$DIR" ]; then
    sed -n '3,23p' "$0" >&2
    exit 1
fi

# First existing, non-empty file among the candidates.
pick() {
    local f
    for f in "$@"; do
        [ -s "$DIR/$f" ] && { printf '%s' "$DIR/$f"; return; }
    done
}

# ARP from every VRF (NX-OS "vrf all", or IOS global plus one file per VRF),
# plus any core-switch ARP passed with -a.
ARP_ALL="$DIR/.arp-all.tmp"
if [ -s "$DIR/show_ip_arp_vrf_all.txt" ]; then
    cat "$DIR/show_ip_arp_vrf_all.txt" > "$ARP_ALL"
else
    cat "$DIR"/show_ip_arp.txt "$DIR"/show_ip_arp_vrf_*.txt "$DIR"/show_arp.txt 2>/dev/null > "$ARP_ALL"
fi
for F in ${EXTRA_ARP[@]+"${EXTRA_ARP[@]}"}; do
    [ -r "$F" ] && cat "$F" >> "$ARP_ALL"
done
ARP=""
[ -s "$ARP_ALL" ] && ARP="$ARP_ALL"
MAC="$(pick show_mac_address-table_dynamic.txt show_mac_address-table.txt show_mac-address-table.txt)"
# Use whichever MAC file actually holds entries (old/new IOS syntax).
for f in show_mac_address-table.txt show_mac-address-table.txt show_mac_address-table_dynamic.txt; do
    if [ -s "$DIR/$f" ] && grep -qiE '[0-9a-f]{4}\.[0-9a-f]{4}\.[0-9a-f]{4}' "$DIR/$f"; then
        MAC="$DIR/$f"; break
    fi
done
STATUS="$(pick show_interface_status.txt show_interfaces_status.txt)"
TRUNK="$(pick show_interface_trunk.txt show_interfaces_trunk.txt)"
CDP="$(pick show_cdp_neighbors_detail.txt)"
LLDP="$(pick show_lldp_neighbors_detail.txt)"

DNS_FILE="$DIR/arp-dns.txt"
: > "$DNS_FILE"

resolve_ip() {
    local ip="$1" name="" t=""
    command -v timeout >/dev/null 2>&1 && t="timeout 3"
    if command -v getent >/dev/null 2>&1; then
        name="$($t getent hosts "$ip" 2>/dev/null | awk '{print $2; exit}')"
    elif command -v host >/dev/null 2>&1; then
        name="$($t host -W 2 "$ip" 2>/dev/null | awk '/domain name pointer/ {sub(/\.$/, "", $NF); print $NF; exit}')"
    elif command -v nslookup >/dev/null 2>&1; then
        name="$($t nslookup "$ip" 2>/dev/null | awk -F'= ' '/name = / {sub(/\.$/, "", $2); print $2; exit}
                                                     /^Name:/ {n = split($0, w, " "); print w[n]; exit}')"
    fi
    printf '%s' "$name"
}

if [ -n "$ARP" ]; then
    # Every IP that has a MAC in the ARP table.
    IPS="$(grep -iE '[0-9a-f]{4}\.[0-9a-f]{4}\.[0-9a-f]{4}' "$ARP" |
           grep -oE '(^|[[:space:]])[0-9]{1,3}(\.[0-9]{1,3}){3}([[:space:]]|$)' |
           tr -d ' \t' | sort -u -t. -k1,1n -k2,2n -k3,3n -k4,4n)"
    for IP in $IPS; do
        NAME=""
        [ "$DO_DNS" -eq 1 ] && NAME="$(resolve_ip "$IP")"
        printf '%s\t%s\n' "$IP" "${NAME:-}" >> "$DNS_FILE"
    done
fi

TSV="$DIR/endpoints.tsv.tmp"
TRUNK_TSV="$DIR/trunk-macs.tsv.tmp"

ARGS=()
[ -s "$DNS_FILE" ] && ARGS+=(kind=dns "$DNS_FILE")
[ -n "$STATUS" ]   && ARGS+=(kind=status "$STATUS")
[ -n "$TRUNK" ]    && ARGS+=(kind=trunk "$TRUNK")
[ -n "$CDP" ]      && ARGS+=(kind=cdp "$CDP")
[ -n "$LLDP" ]     && ARGS+=(kind=lldp "$LLDP")
[ -n "$ARP" ]      && ARGS+=(kind=arp "$ARP")
[ -n "$MAC" ]      && ARGS+=(kind=mac "$MAC")

if [ "${#ARGS[@]}" -eq 0 ]; then
    echo "Endpoints: no ARP or MAC output found in $DIR"
    exit 0
fi

awk -v tfile="$TRUNK_TSV" '
BEGIN {
    OFS = "\t"
    H = "[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]"
    macre = "^" H "\\." H "\\." H "$"
    ipre = "^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+$"
}
function norm(p,   s) {
    s = tolower(p)
    sub(/^tengigabitethernet/, "te", s);   sub(/^twentyfivegige/, "twe", s)
    sub(/^twogigabitethernet/, "tw", s);   sub(/^fivegigabitethernet/, "fi", s)
    sub(/^fortygigabitethernet/, "fo", s); sub(/^hundredgige/, "hu", s)
    sub(/^gigabitethernet/, "gi", s);      sub(/^fastethernet/, "fa", s)
    sub(/^appgigabitethernet/, "ap", s);   sub(/^port-channel/, "po", s)
    sub(/^ethernet/, "eth", s)
    return s
}
function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
function addnbr(port, name,   k) {
    name = trim(name); if (name == "") return
    k = norm(port)
    if (index(";" nbr[k] ";", ";" name ";") == 0) nbr[k] = (nbr[k] == "" ? name : nbr[k] ";" name)
}
function row(vlan, mac, ip, svi, port,   k, mode) {
    k = norm(port)
    mode = istrunk[k] ? "trunk" : (stvlan[k] == "routed" ? "routed" : (port ~ /^\(/ ? "" : "access"))
    print vlan, mac, ip, dns[ip], svi, port, mode, desc[k], nbr[k]
    if (istrunk[k]) print port, vlan, mac, ip, dns[ip], desc[k], nbr[k] > tfile
}

kind == "dns" { split($0, d, "\t"); dns[d[1]] = d[2]; next }

kind == "status" {
    if ($1 == "Port" && $0 ~ /Name/ && $0 ~ /Status/) {
        ns = index($0, "Name"); ss = index($0, "Status"); next
    }
    if (ns && $1 ~ /[0-9]/) {
        k = norm($1)
        desc[k] = trim(substr($0, ns, ss - ns))
        split(trim(substr($0, ss)), sc, /[ \t]+/)
        stvlan[k] = sc[2]
        if (sc[2] == "trunk") istrunk[k] = 1
    }
    next
}

kind == "trunk" {
    if (FNR == 1) sec = 0
    if ($1 == "Port") { sec++; next }
    if (sec == 1 && $1 ~ /^[A-Za-z-]+[0-9]/) istrunk[norm($1)] = 1
    next
}

kind == "cdp" {
    if ($0 ~ /Device ID:/) { dev = $0; sub(/.*Device ID:[ ]*/, "", dev) }
    else if ($0 ~ /^Interface:/) {
        l = $0; sub(/^Interface:[ ]*/, "", l); sub(/,.*/, "", l)
        addnbr(l, dev " (cdp)")
    }
    next
}

kind == "lldp" {
    if ($0 ~ /^Chassis id:/ || $0 ~ /^-----/) { lp = ""; sn = "" }
    if ($0 ~ /^Local Intf:/ || $0 ~ /^Local Port id:/) { lp = $0; sub(/^[^:]*:[ ]*/, "", lp) }
    if ($0 ~ /^System Name:/) { sn = $0; sub(/^System Name:[ ]*/, "", sn) }
    if (lp != "" && sn != "") { addnbr(lp, sn " (lldp)"); lp = ""; sn = "" }
    next
}

kind == "arp" {
    m = 0; ip = ""
    for (i = 1; i <= NF; i++) {
        if (!m && $i ~ macre) m = i
        if (ip == "" && $i ~ ipre) ip = $i
    }
    if (!m || ip == "") next
    mac = tolower($m)
    svi = $(m + 1); if (svi == "ARPA") svi = $(m + 2)
    if (index(" " arpips[mac] " ", " " ip " ") == 0)
        arpips[mac] = (arpips[mac] == "" ? ip : arpips[mac] " " ip)
    arpif[mac, ip] = svi
    next
}

kind == "mac" {
    m = 0
    for (i = 1; i <= NF; i++) if ($i ~ macre) { m = i; break }
    if (!m || m < 2) next
    vlan = $(m - 1); port = $NF
    if (vlan !~ /^[0-9]+$/) next
    if (port ~ /^(CPU|Router|Switch|Drop|Self)$/ || port ~ /sup-eth|\(R\)/) next
    mac = tolower($m)
    n++; mv[n] = vlan; mm[n] = mac; mp[n] = port
    seen[mac] = 1
    next
}

END {
    print "VLAN", "MAC", "IP", "DNS Name", "L3 Interface", "Cisco Port", "Port Mode", "Port Description", "CDP/LLDP Neighbor"
    print "Port", "VLAN", "MAC", "IP", "DNS Name", "Port Description", "CDP/LLDP Neighbor" > tfile
    for (r = 1; r <= n; r++) {
        mac = mm[r]
        if (arpips[mac] == "") { row(mv[r], mac, "", "", mp[r]); continue }
        c = split(arpips[mac], ips, " ")
        for (j = 1; j <= c; j++) row(mv[r], mac, ips[j], arpif[mac, ips[j]], mp[r])
    }
    # ARP entries with no MAC-table entry (routed ports, aged-out MACs, local SVIs)
    for (mac in arpips) {
        if (seen[mac]) continue
        c = split(arpips[mac], ips, " ")
        for (j = 1; j <= c; j++) {
            svi = arpif[mac, ips[j]]
            v = svi; if (tolower(v) ~ /^vlan[0-9]+$/) sub(/^[Vv]lan/, "", v); else v = ""
            row(v, mac, ips[j], svi, (tolower(svi) ~ /^vlan/ ? "(not in MAC table)" : svi))
        }
    }
}
' "${ARGS[@]}" > "$TSV"

to_csv() {
    awk -F'\t' '{
        for (i = 1; i <= NF; i++) {
            f = $i; gsub(/"/, "\"\"", f)
            printf "%s\"%s\"", (i > 1 ? "," : ""), f
        }
        printf "\n"
    }' "$1"
}

to_txt() {
    if command -v column >/dev/null 2>&1; then
        # column collapses empty fields; pad them with "-" first
        awk -F'\t' -v OFS='\t' '{ for (i = 1; i <= NF; i++) if ($i == "") $i = "-"; print }' "$1" |
            column -t -s "$(printf '\t')"
    else
        cat "$1"
    fi
}

to_csv "$TSV"       > "$DIR/endpoints.csv"
to_txt "$TSV"       > "$DIR/endpoints.txt"
to_csv "$TRUNK_TSV" > "$DIR/trunk-macs.csv"
to_txt "$TRUNK_TSV" > "$DIR/trunk-macs.txt"

ROWS=$(( $(wc -l < "$TSV") - 1 ))
TROWS=$(( $(wc -l < "$TRUNK_TSV") - 1 ))
ARPN=$(wc -l < "$DNS_FILE")
RESOLVED=$(awk -F'\t' '$2 != ""' "$DNS_FILE" | wc -l)
rm -f "$TSV" "$TRUNK_TSV" "$DIR/.arp-all.tmp"

echo "Endpoints: ${ROWS} rows, ${TROWS} MACs on trunk ports, ${RESOLVED}/${ARPN} ARP IPs resolved in DNS"
