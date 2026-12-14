#!/bin/bash
#
# cisco-ios-pre-change.sh
# Collect a read-only pre-change baseline from one or more Cisco IOS and IOS-XE switches.
#
# Usage:
#   ./cisco-ios-pre-change.sh [options] [switch1 switch2 ...]
#
# Options:
#   -o <directory>  Base output directory (default: /tmp/ios-reports)
#   -u <username>   SSH username (default: current user)
#   -p <port>       SSH port (default: 22)
#   -f <file>       Read switch hostnames from a file
#   -h              Show help

set -u
umask 027

OUT_BASE="/tmp/ios-reports"
SSH_USER=""
SSH_PORT="22"
SWITCH_FILE=""

usage() {
    sed -n '3,18p' "$0"
}

while getopts ":o:u:p:f:Bnh" opt; do
    case "$opt" in
        o) OUT_BASE="$OPTARG" ;;
        u) SSH_USER="$OPTARG" ;;
        p) SSH_PORT="$OPTARG" ;;
        f) SWITCH_FILE="$OPTARG" ;;
        h)
            usage
            exit 0
            ;;
        :)
            echo "Missing value for option: -$OPTARG" >&2
            usage >&2
            exit 1
            ;;
        \?)
            echo "Unknown option: -$OPTARG" >&2
            usage >&2
            exit 1
            ;;
    esac
done
shift $((OPTIND - 1))

TARGETS=("$@")

if [ -n "$SWITCH_FILE" ]; then
    if [ ! -r "$SWITCH_FILE" ]; then
        echo "Cannot read switch list file: $SWITCH_FILE" >&2
        exit 1
    fi

    while IFS= read -r LINE || [ -n "$LINE" ]; do
        LINE="$(printf '%s' "$LINE" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//;s/[[:space:]]*#.*$//')"
        [ -n "$LINE" ] || continue
        TARGETS+=("$LINE")
    done < "$SWITCH_FILE"
fi

if [ "${#TARGETS[@]}" -lt 1 ]; then
    echo "At least one IOS or IOS-XE switch hostname or address is required." >&2
    echo "Use command-line hosts or specify a switch list with -f <file>." >&2
    usage >&2
    exit 1
fi

if ! command -v ssh >/dev/null 2>&1; then
    echo "ssh is required but was not found in PATH." >&2
    exit 1
fi

TIMESTAMP="$(date '+%Y%m%d-%H%M%S')"
OUT_DIR="${OUT_BASE}/${TIMESTAMP}"
mkdir -p "$OUT_DIR" || {
    echo "Cannot create output directory: $OUT_DIR" >&2
    exit 1
}
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

RUN_SUMMARY="${OUT_DIR}/summary.txt"
COMMAND_HISTORY="${OUT_DIR}/command-history.txt"
COLLECTION_LOG="${OUT_DIR}/collection.log"

echo "Cisco IOS/IOS-XE Command History" > "$COMMAND_HISTORY"
echo "Generated : $(date '+%F %T %Z')" >> "$COMMAND_HISTORY"
echo "Cisco IOS/IOS-XE Collection Log" > "$COLLECTION_LOG"
echo "Generated : $(date '+%F %T %Z')" >> "$COLLECTION_LOG"

{
    echo "Cisco IOS/IOS-XE Pre-Change Report"
    echo "Generated : $(date '+%F %T %Z')"
    echo "Script    : $(basename "$0")"
    echo "Targets   : ${TARGETS[*]}"
    echo "Report    : $OUT_DIR"
    echo
} > "$RUN_SUMMARY"

run_ios_command() {
    local host="$1"
    local label="$2"
    local command="$3"
    local destination="$4"
    local status
    local executed_at

    executed_at="$(date '+%F %T %Z')"
    printf '[%s] host=%s command=%s output=%s\n' \
        "$executed_at" "$host" "$command" "$destination" >> "$COLLECTION_LOG"
    printf '[%s] %s | %s\n' \
        "$executed_at" "$host" "$command" >> "$COMMAND_HISTORY"

    if [ -n "$SSH_USER" ]; then
        ssh -T -p "$SSH_PORT" -o BatchMode=yes -o ConnectTimeout=15 \
            "${SSH_USER}@${host}" "terminal length 0; $command" \
            > "$destination" 2>&1
    else
        ssh -T -p "$SSH_PORT" -o BatchMode=yes -o ConnectTimeout=15 \
            "$host" "terminal length 0; $command" \
            > "$destination" 2>&1
    fi
    status=$?

    if [ "$status" -ne 0 ]; then
        printf '[%s] %s: FAILED (exit %d)\n' \
            "$host" "$label" "$status" >> "$RUN_SUMMARY"
        printf '[%s] host=%s status=FAILED exit=%d command=%s\n' \
            "$(date '+%F %T %Z')" "$host" "$status" "$command" >> "$COLLECTION_LOG"
        printf '[%s] %s | %s | FAILED (exit %d)\n' \
            "$(date '+%F %T %Z')" "$host" "$command" "$status" >> "$COMMAND_HISTORY"
    else
        printf '[%s] host=%s status=OK command=%s\n' \
            "$(date '+%F %T %Z')" "$host" "$command" >> "$COLLECTION_LOG"
        printf '[%s] %s | %s | OK\n' \
            "$(date '+%F %T %Z')" "$host" "$command" >> "$COMMAND_HISTORY"
    fi
}

SAFE_COMMON_COMMANDS="
show clock
show hostname
show version
show inventory
show env all
show environment
show environment power all
show power inline
show stack-power
show module
show redundancy
show processes cpu sorted
show processes memory sorted
show system
show interfaces status
show interfaces
show interface counters
show interface counters errors
show interfaces trunk
show etherchannel summary
show spanning-tree summary
show cdp neighbors detail
show lldp neighbors detail
show logging
show running-config | include ^logging
show snmp
show snmp community
show running-config | include ^snmp-server
show ip interface brief
show ip route
show ipv6 interface brief
show ipv6 route
show ip arp
show mac-address-table
show mac address-table
show mac address-table count
show vrf
show vrf brief
show file systems
dir flash:
dir bootflash:
"

for HOST in "${TARGETS[@]}"; do
    [ -n "$HOST" ] || continue

    SAFE_HOST="$(printf '%s' "$HOST" | tr '/:*?\"<>|\\' '___________')"
    SWITCH_DIR="${OUT_DIR}/${SAFE_HOST}"
    mkdir -p "$SWITCH_DIR/modules"

    echo "[$HOST] Starting pre-change collection..."
    printf '[%s]\nSwitch : %s\n' "$(date '+%F %T %Z')" "$HOST" >> "$RUN_SUMMARY"

    # Broadcast-ping each up VLAN SVI subnet so ARP and MAC tables are
    # populated before they are collected. Hosts that ignore broadcast ICMP
    # still answer the switch's ARP for the reply, if any is sent.
    if [ "$DO_PING" -eq 1 ] && [ -r "$HELPER" ]; then
        mkdir -p "$SWITCH_DIR/broadcast-ping"
        IPIF_FILE="$SWITCH_DIR/broadcast-ping/show_ip_interface.txt"
        run_ios_command "$HOST" "broadcast-ping-interfaces" "show ip interface" "$IPIF_FILE"
        PINGS=0
        while read -r IFC VRF BCAST; do
            [ -n "$BCAST" ] || continue
            if [ "$VRF" = "-" ]; then PCMD="ping $BCAST repeat 2 timeout 1"; else PCMD="ping vrf $VRF $BCAST repeat 2 timeout 1"; fi
            run_ios_command "$HOST" "ping_$IFC" "$PCMD" \
                "$SWITCH_DIR/broadcast-ping/ping_${IFC}_${BCAST}.txt"
            PINGS=$((PINGS + 1))
        done <<PINGEOF
$(bash "$HELPER" --vlan-broadcasts ios "$IPIF_FILE")
PINGEOF
        echo "Bcast ping: $PINGS VLAN subnet(s)" >> "$RUN_SUMMARY"
        sleep 2
    fi

    while IFS= read -r COMMAND; do
        COMMAND="$(printf '%s' "$COMMAND" | sed 's/^ *//;s/ *$//')"
        [ -n "$COMMAND" ] || continue

        LABEL="$(printf '%s' "$COMMAND" | sed 's/[^A-Za-z0-9_.-]/_/g')"
        run_ios_command "$HOST" "$LABEL" "$COMMAND" "${SWITCH_DIR}/${LABEL}.txt"
    done <<EOF
$SAFE_COMMON_COMMANDS
EOF

    # Per-VRF tables: IOS show ip arp / show ip route cover only the global table.
    VRF_LIST="$(awk 'NR > 1 && NF >= 2 && $1 != "Name" && $0 ~ /^  [^ ]/ {print $1}' \
        "${SWITCH_DIR}/show_vrf_brief.txt" 2>/dev/null | sort -u)"
    printf 'VRFs     : %s\n' "$(printf '%s' "${VRF_LIST:-none}" | paste -sd, -)" >> "$RUN_SUMMARY"
    for VRF in $VRF_LIST; do
        for COMMAND in \
            "show ip arp vrf $VRF" \
            "show ip route vrf $VRF" \
            "show ipv6 route vrf $VRF"
        do
            LABEL="$(printf '%s' "$COMMAND" | sed 's/[^A-Za-z0-9_.-]/_/g')"
            run_ios_command "$HOST" "$LABEL" "$COMMAND" "${SWITCH_DIR}/${LABEL}.txt"
        done
    done

    if [ -r "$HELPER" ]; then
        bash "$HELPER" $DNS_FLAG "$SWITCH_DIR" | tee -a "$RUN_SUMMARY" | sed "s/^/[$HOST] /"
    fi

    echo "Output   : $SWITCH_DIR" >> "$RUN_SUMMARY"
    echo >> "$RUN_SUMMARY"
    echo "[$HOST] Collection complete."
done

ARCHIVE="${OUT_DIR}.tar.gz"
if command -v tar >/dev/null 2>&1; then
    tar -C "$OUT_BASE" -czf "$ARCHIVE" "$(basename "$OUT_DIR")" 2>/dev/null \
        && printf 'Archive: %s\n' "$ARCHIVE" | tee -a "$COLLECTION_LOG"
fi

echo "Summary: $RUN_SUMMARY"
echo "Command history: $COMMAND_HISTORY"
echo "Collection log: $COLLECTION_LOG"
echo "Report: $OUT_DIR"
