#!/bin/bash
#
# cisco-nxos-pre-change.sh
# Collect a read-only pre-change baseline from one or more Cisco NX-OS switches,
# including module-specific information for chassis with multiple modules.
#
# Usage:
#   ./cisco-nxos-pre-change.sh [options] <switch1> [switch2 ...]
#
# Options:
#   -o <directory>  Base output directory (default: ./nxos-pre-change)
#   -u <username>   SSH username (default: current user)
#   -p <port>       SSH port (default: 22)
#   -h              Show help
#
# SSH host keys and authentication are handled by the local SSH configuration.
# BatchMode is enabled so the script will not prompt for passwords.

set -u
umask 027

OUT_BASE="./nxos-pre-change"
SSH_USER=""
SSH_PORT="22"

usage() {
    sed -n '4,18p' "$0"
}

while getopts ":o:u:p:h" opt; do
    case "$opt" in
        o) OUT_BASE="$OPTARG" ;;
        u) SSH_USER="$OPTARG" ;;
        p) SSH_PORT="$OPTARG" ;;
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

if [ "$#" -lt 1 ]; then
    echo "At least one NX-OS switch hostname or address is required." >&2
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

RUN_SUMMARY="${OUT_DIR}/summary.txt"
{
    echo "Cisco NX-OS Pre-Change Report"
    echo "Generated : $(date '+%F %T %Z')"
    echo "Script    : $(basename "$0")"
    echo "Targets   : $*"
    echo
} > "$RUN_SUMMARY"

run_nxos_command() {
    local host="$1"
    local label="$2"
    local command="$3"
    local destination="$4"
    local status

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
show environment fan
show feature
show system uptime
show processes cpu sorted
show processes memory
show interface status
show interface brief
show interface counters errors
show port-channel summary
show lacp neighbor
show vpc brief
show spanning-tree summary
show cdp neighbors detail
show lldp neighbors detail
show logging last 250
show system redundancy status
show mac address-table count
show ip route summary
show vrf
"

for HOST in "$@"; do
    if [ -z "$HOST" ]; then
        continue
    fi

    SAFE_HOST="$(printf '%s' "$HOST" | tr '/:*?\"<>|\\' '___________')"
    SWITCH_DIR="${OUT_DIR}/${SAFE_HOST}"
    mkdir -p "$SWITCH_DIR/modules"

    echo "[$HOST] Starting pre-change collection..."
    printf '[%s]\nSwitch : %s\n' "$(date '+%F %T %Z')" "$HOST" >> "$RUN_SUMMARY"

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

    echo "Output   : $SWITCH_DIR" >> "$RUN_SUMMARY"
    echo >> "$RUN_SUMMARY"

    echo "[$HOST] Collection complete."
done

ARCHIVE="${OUT_DIR}.tar.gz"
if command -v tar >/dev/null 2>&1; then
    tar -C "$OUT_BASE" -czf "$ARCHIVE" "$(basename "$OUT_DIR")" 2>/dev/null \
        && echo "Archive: $ARCHIVE"
fi

echo "Summary: $RUN_SUMMARY"
