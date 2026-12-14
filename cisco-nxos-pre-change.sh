#!/bin/bash
#
# cisco-nxos-pre-change.sh
# Collect a read-only pre-change baseline from one or more Cisco NX-OS switches,
# including module-specific information for chassis with multiple modules.
#
# Usage:
#   ./cisco-nxos-pre-change.sh [options] [switch1 switch2 ...]
#
# Options:
#   -o <directory>  Base output directory (default: /tmp/reports)
#   -u <username>   SSH username (default: current user)
#   -p <port>       SSH port (default: 22)
#   -f <file>       Read switch hostnames from a file
#   -B              Skip the broadcast ping of VLAN SVI subnets
#   -n              Skip reverse DNS lookups of ARP IP addresses
#   -h              Show help
#
# SSH host keys and authentication are handled by the local SSH configuration.
# BatchMode is enabled so the script will not prompt for passwords.

set -u
umask 027

OUT_BASE="/tmp/reports"
SSH_USER=""
SSH_PORT="22"
SWITCH_FILE=""
DO_PING=1
DNS_FLAG=""
HELPER="$(cd "$(dirname "$0")" && pwd)/cisco-endpoint-table.sh"

usage() {
    sed -n '4,20p' "$0"
}

while getopts ":o:u:p:f:Bnh" opt; do
    case "$opt" in
        o) OUT_BASE="$OPTARG" ;;
        u) SSH_USER="$OPTARG" ;;
        p) SSH_PORT="$OPTARG" ;;
        f) SWITCH_FILE="$OPTARG" ;;
        B) DO_PING=0 ;;
        n) DNS_FLAG="-n" ;;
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
    echo "At least one NX-OS switch hostname or address is required." >&2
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
echo "Cisco NX-OS Command History" > "$COMMAND_HISTORY"
echo "Generated : $(date '+%F %T %Z')" >> "$COMMAND_HISTORY"
echo "Cisco NX-OS Collection Log" > "$COLLECTION_LOG"
echo "Generated : $(date '+%F %T %Z')" >> "$COLLECTION_LOG"
{
    echo "Cisco NX-OS Pre-Change Report"
    echo "Generated : $(date '+%F %T %Z')"
    echo "Script    : $(basename "$0")"
    echo "Targets   : ${TARGETS[*]}"
    echo "Report    : $OUT_DIR"
    echo
} > "$RUN_SUMMARY"

run_nxos_command() {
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
show module
show environment
show environment temperature
show environment power
show environment power detail
show environment fan
show feature
show system uptime
show processes cpu sorted
show processes memory
show interface status
show interface brief
show interface counters errors
show port-channel summary
show interface trunk
show lacp neighbor
show vpc brief
show spanning-tree summary
show cdp neighbors detail
show lldp neighbors detail
show logging last 250
show logging
show logging server
show running-config | include '^logging'
show snmp
show snmp community
show running-config | include '^snmp-server'
show system redundancy status
show ip interface brief
show ip interface brief vrf all
show ip route
show ip route summary
show ip route vrf all
show ip route summary vrf all
show ipv6 interface brief
show ipv6 interface brief vrf all
show ipv6 route
show ipv6 route vrf all
show arp
show ip arp vrf all
show arp summary
show mac address-table
show mac address-table count
show mac address-table dynamic
show vrf
show vrf interface
show filesystem
show system resources
dir bootflash:
dir flash:
"

for HOST in "${TARGETS[@]}"; do
    if [ -z "$HOST" ]; then
        continue
    fi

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
        IPIF_FILE="$SWITCH_DIR/broadcast-ping/show_ip_interface_vrf_all.txt"
        run_nxos_command "$HOST" "broadcast-ping-interfaces" "show ip interface vrf all" "$IPIF_FILE"
        PINGS=0
        while read -r IFC VRF BCAST; do
            [ -n "$BCAST" ] || continue
            if [ "$VRF" = "-" ]; then PCMD="ping $BCAST count 2 timeout 1"; else PCMD="ping $BCAST vrf $VRF count 2 timeout 1"; fi
            run_nxos_command "$HOST" "ping_$IFC" "$PCMD" \
                "$SWITCH_DIR/broadcast-ping/ping_${IFC}_${BCAST}.txt"
            PINGS=$((PINGS + 1))
        done <<PINGEOF
$(bash "$HELPER" --vlan-broadcasts nxos "$IPIF_FILE")
PINGEOF
        echo "Bcast ping: $PINGS VLAN subnet(s)" >> "$RUN_SUMMARY"
        sleep 2
    fi

    while IFS= read -r COMMAND; do
        COMMAND="$(printf '%s' "$COMMAND" | sed 's/^ *//;s/ *$//')"
        [ -n "$COMMAND" ] || continue

        LABEL="$(printf '%s' "$COMMAND" | sed 's/[^A-Za-z0-9_.-]/_/g')"
        run_nxos_command "$HOST" "$LABEL" "$COMMAND" "${SWITCH_DIR}/${LABEL}.txt"
    done <<EOF
$SAFE_COMMON_COMMANDS
EOF

    MODULE_OUTPUT="${SWITCH_DIR}/show_module.txt"
    SLOT_LIST="$(
        sed -nE \
            's/^([0-9]+)[[:space:]]+[0-9]+[[:space:]]+[^[:space:]]+.*/\1/p
             s/^([0-9]+)[[:space:]]+[[:alnum:]_-]+[[:space:]]+.*/\1/p' \
            "$MODULE_OUTPUT" 2>/dev/null |
            sort -n -u
    )"

    if [ -n "$SLOT_LIST" ]; then
        printf 'Modules  : %s\n' "$(printf '%s' "$SLOT_LIST" | paste -sd, -)" \
            >> "$RUN_SUMMARY"

        for SLOT in $SLOT_LIST; do
            MODULE_DIR="${SWITCH_DIR}/modules/module-${SLOT}"
            mkdir -p "$MODULE_DIR"

            for COMMAND in \
                "show module $SLOT" \
                "show module $SLOT status" \
                "show module $SLOT details" \
                "show environment module $SLOT" \
                "show diagnostic result module $SLOT"
            do
                LABEL="$(printf '%s' "$COMMAND" | sed 's/[^A-Za-z0-9_.-]/_/g')"
                run_nxos_command \
                    "$HOST" \
                    "$LABEL" \
                    "$COMMAND" \
                    "${MODULE_DIR}/${LABEL}.txt"
            done
        done
    else
        echo "Modules  : could not detect slot numbers from show module" >> "$RUN_SUMMARY"
    fi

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
