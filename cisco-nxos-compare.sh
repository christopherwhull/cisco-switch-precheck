#!/bin/bash
#
# cisco-nxos-compare.sh
# Compare a before report and an after report from cisco-nxos-pre-change.sh.
# By default every switch found in both reports is compared; use -s to
# compare just one.
#
# Usage:
#   ./cisco-nxos-compare.sh [options] <before-report> <after-report>
#
# Options:
#   -s <switch>    Compare only this switch directory
#   -o <directory> Output directory (default: ./nxos-comparison)
#   -h             Show help
#
# Output:
#   One switch : <out>/<switch>-<timestamp>/
#   Several    : <out>/all-switches-<timestamp>/<switch>/ for each switch,
#                plus summary.txt and index.html covering all of them

set -u
umask 027

OUT_BASE="./nxos-comparison"
SWITCH_NAME=""

usage() {
    sed -n '3,19p' "$0"
}

while getopts ":s:o:h" opt; do
    case "$opt" in
        s) SWITCH_NAME="$OPTARG" ;;
        o) OUT_BASE="$OPTARG" ;;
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

if [ "$#" -ne 2 ]; then
    echo "Exactly two report directories are required: before and after." >&2
    usage >&2
    exit 1
fi

BEFORE_REPORT="$1"
AFTER_REPORT="$2"

if [ ! -d "$BEFORE_REPORT" ]; then
    echo "Before report directory not found: $BEFORE_REPORT" >&2
    exit 1
fi

if [ ! -d "$AFTER_REPORT" ]; then
    echo "After report directory not found: $AFTER_REPORT" >&2
    exit 1
fi

if ! command -v diff >/dev/null 2>&1; then
    echo "diff is required but was not found in PATH." >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Work out which switches to compare.
# Each report root holds one directory per switch (plus run-level files such
# as summary.txt). SWITCHES gets the switch directories present in BOTH
# reports; ONLY_BEFORE / ONLY_AFTER list switches found in just one of them.
# ---------------------------------------------------------------------------
SWITCHES=()
ONLY_BEFORE=()
ONLY_AFTER=()

if [ -n "$SWITCH_NAME" ]; then
    if [ ! -d "${BEFORE_REPORT}/${SWITCH_NAME}" ] || [ ! -d "${AFTER_REPORT}/${SWITCH_NAME}" ]; then
        echo "Switch directory '${SWITCH_NAME}' not found in both reports." >&2
        exit 1
    fi
    SWITCHES=("$SWITCH_NAME")
else
    for CANDIDATE in "$BEFORE_REPORT"/*/; do
        [ -d "$CANDIDATE" ] || continue
        NAME="$(basename "$CANDIDATE")"
        if [ -d "${AFTER_REPORT}/${NAME}" ]; then
            SWITCHES+=("$NAME")
        else
            ONLY_BEFORE+=("$NAME")
        fi
    done
    for CANDIDATE in "$AFTER_REPORT"/*/; do
        [ -d "$CANDIDATE" ] || continue
        NAME="$(basename "$CANDIDATE")"
        [ -d "${BEFORE_REPORT}/${NAME}" ] || ONLY_AFTER+=("$NAME")
    done
fi

if [ "${#SWITCHES[@]}" -eq 0 ]; then
    echo "Could not find any switch directory present in both reports." >&2
    echo "Use -s <switch-directory-name> to select a specific switch." >&2
    exit 1
fi

TIMESTAMP="$(date '+%Y%m%d-%H%M%S')"

safe_name() {
    printf '%s' "$1" | tr '/:*?\"<>|\\' '___________'
}

escape_html() {
    sed \
        -e 's/&/\&amp;/g' \
        -e 's/</\&lt;/g' \
        -e 's/>/\&gt;/g'
}

# ---------------------------------------------------------------------------
# compare_switch <switch> <output-dir>
# Compares one switch's before and after directories and writes summary.txt,
# comparison.html and one diff-*.diff per changed file into <output-dir>.
# Sets CHANGED_FILES, ADDED_FILES, REMOVED_FILES and TOTAL_DIFFERENCES.
# ---------------------------------------------------------------------------
compare_switch() {
    local SW="$1"
    local COMPARE_DIR="$2"
    local BEFORE_DIR="${BEFORE_REPORT}/${SW}"
    local AFTER_DIR="${AFTER_REPORT}/${SW}"
    local SUMMARY="${COMPARE_DIR}/summary.txt"
    local HTML_REPORT="${COMPARE_DIR}/comparison.html"
    local ALL_FILES RELATIVE_FILE BEFORE_FILE AFTER_FILE DIFF_FILE DIFF

    CHANGED_FILES=0
    ADDED_FILES=0
    REMOVED_FILES=0

    {
        echo "Cisco NX-OS Before/After Comparison"
        echo "Generated : $(date '+%F %T %Z')"
        echo "Switch    : $SW"
        echo "Before    : $BEFORE_DIR"
        echo "After     : $AFTER_DIR"
        echo "Report    : $COMPARE_DIR"
        echo
    } > "$SUMMARY"

    ALL_FILES="$(
        {
            (cd "$BEFORE_DIR" && find . -type f -print)
            (cd "$AFTER_DIR" && find . -type f -print)
        } |
        sort -u |
        sed 's|^\./||' |
        grep -vE '^(summary\.txt|command-history\.txt|collection\.log)$' || true
    )"

    while IFS= read -r RELATIVE_FILE; do
        [ -n "$RELATIVE_FILE" ] || continue

        BEFORE_FILE="${BEFORE_DIR}/${RELATIVE_FILE}"
        AFTER_FILE="${AFTER_DIR}/${RELATIVE_FILE}"

        if [ -f "$BEFORE_FILE" ] && [ -f "$AFTER_FILE" ]; then
            if ! diff -q "$BEFORE_FILE" "$AFTER_FILE" >/dev/null 2>&1; then
                CHANGED_FILES=$((CHANGED_FILES + 1))
                DIFF_FILE="${COMPARE_DIR}/diff-${RELATIVE_FILE//\//-}.diff"
                diff -u --label "before/${RELATIVE_FILE}" --label "after/${RELATIVE_FILE}" \
                    "$BEFORE_FILE" "$AFTER_FILE" > "$DIFF_FILE" 2>&1 || true
                printf 'CHANGED %s\n' "$RELATIVE_FILE" >> "$SUMMARY"
            fi
        elif [ -f "$BEFORE_FILE" ]; then
            REMOVED_FILES=$((REMOVED_FILES + 1))
            printf 'REMOVED %s (present before, missing after)\n' "$RELATIVE_FILE" >> "$SUMMARY"
        else
            ADDED_FILES=$((ADDED_FILES + 1))
            printf 'ADDED %s (missing before, present after)\n' "$RELATIVE_FILE" >> "$SUMMARY"
        fi
    done <<EOF
$ALL_FILES
EOF

    TOTAL_DIFFERENCES=$((CHANGED_FILES + ADDED_FILES + REMOVED_FILES))
    {
        echo
        echo "Summary"
        echo "Changed  : $CHANGED_FILES"
        echo "Added    : $ADDED_FILES"
        echo "Removed  : $REMOVED_FILES"
        echo "Total    : $TOTAL_DIFFERENCES"
    } >> "$SUMMARY"

    {
        cat <<EOF
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>NX-OS Before/After Comparison - $(printf '%s' "$SW" | escape_html)</title>
<style>
body { max-width: 960px; margin: 32px auto; padding: 0 24px 48px; color: #1f2328; font: 16px/1.6 sans-serif; }
h1, h2 { color: #1f3864; }
table { width: 100%; border-collapse: collapse; }
th, td { text-align: left; padding: 8px 10px; border: 1px solid #d1d9e0; }
th { background: #f6f8fa; }
pre { background: #f6f8fa; border: 1px solid #d1d9e0; border-radius: 6px; padding: 14px 16px; overflow-x: auto; }
.diff { color: #24292f; }
</style>
</head>
<body>
<h1>NX-OS Before/After Comparison</h1>
<table>
<tr><th>Switch</th><td>$(printf '%s' "$SW" | escape_html)</td></tr>
<tr><th>Before</th><td>$(printf '%s' "$BEFORE_DIR" | escape_html)</td></tr>
<tr><th>After</th><td>$(printf '%s' "$AFTER_DIR" | escape_html)</td></tr>
<tr><th>Changed files</th><td>$CHANGED_FILES</td></tr>
<tr><th>Added files</th><td>$ADDED_FILES</td></tr>
<tr><th>Removed files</th><td>$REMOVED_FILES</td></tr>
</table>
<h2>Differences</h2>
<pre>
EOF

        escape_html < "$SUMMARY"

        echo "</pre>"

        for DIFF in "$COMPARE_DIR"/diff-*.diff; do
            [ -f "$DIFF" ] || continue
            echo "<h2>$(basename "$DIFF" | escape_html)</h2>"
            echo "<pre class=\"diff\">"
            escape_html < "$DIFF"
            echo "</pre>"
        done

        cat <<'EOF'
</body>
</html>
EOF
    } > "$HTML_REPORT"
}

make_dir() {
    mkdir -p "$1" || {
        echo "Cannot create comparison directory: $1" >&2
        exit 1
    }
}

# ---------------------------------------------------------------------------
# One switch: same layout as before, <out>/<switch>-<timestamp>/
# ---------------------------------------------------------------------------
if [ "${#SWITCHES[@]}" -eq 1 ] && [ "${#ONLY_BEFORE[@]}" -eq 0 ] && [ "${#ONLY_AFTER[@]}" -eq 0 ]; then
    COMPARE_DIR="${OUT_BASE}/$(safe_name "${SWITCHES[0]}")-${TIMESTAMP}"
    make_dir "$COMPARE_DIR"
    COMPARE_DIR="$(cd "$COMPARE_DIR" && pwd)"

    compare_switch "${SWITCHES[0]}" "$COMPARE_DIR"

    echo "Comparison report: $COMPARE_DIR"
    echo "Text summary: ${COMPARE_DIR}/summary.txt"
    echo "HTML summary: ${COMPARE_DIR}/comparison.html"
    exit 0
fi

# ---------------------------------------------------------------------------
# Several switches (or switches missing from one report):
# <out>/all-switches-<timestamp>/<switch>/ per switch, plus an overall
# summary.txt and index.html.
# ---------------------------------------------------------------------------
RUN_DIR="${OUT_BASE}/all-switches-${TIMESTAMP}"
make_dir "$RUN_DIR"
RUN_DIR="$(cd "$RUN_DIR" && pwd)"
RUN_SUMMARY="${RUN_DIR}/summary.txt"
RUN_HTML="${RUN_DIR}/index.html"
ROWS_FILE="$(mktemp)"
trap 'rm -f "$ROWS_FILE"' EXIT

{
    echo "Cisco NX-OS Before/After Comparison - all switches"
    echo "Generated : $(date '+%F %T %Z')"
    echo "Before    : $BEFORE_REPORT"
    echo "After     : $AFTER_REPORT"
    echo "Report    : $RUN_DIR"
    echo
    printf '%-40s %8s %6s %8s %6s\n' "SWITCH" "CHANGED" "ADDED" "REMOVED" "TOTAL"
} > "$RUN_SUMMARY"

SWITCHES_WITH_DIFFS=0
for SW in "${SWITCHES[@]}"; do
    SW_DIR="${RUN_DIR}/$(safe_name "$SW")"
    make_dir "$SW_DIR"
    compare_switch "$SW" "$SW_DIR"
    [ "$TOTAL_DIFFERENCES" -gt 0 ] && SWITCHES_WITH_DIFFS=$((SWITCHES_WITH_DIFFS + 1))

    printf '%-40s %8s %6s %8s %6s\n' "$SW" "$CHANGED_FILES" "$ADDED_FILES" "$REMOVED_FILES" "$TOTAL_DIFFERENCES" >> "$RUN_SUMMARY"
    printf '<tr><td><a href="%s/comparison.html">%s</a></td><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>\n' \
        "$(safe_name "$SW" | escape_html)" "$(printf '%s' "$SW" | escape_html)" \
        "$CHANGED_FILES" "$ADDED_FILES" "$REMOVED_FILES" "$TOTAL_DIFFERENCES" >> "$ROWS_FILE"
    echo "  $SW: $TOTAL_DIFFERENCES difference(s)"
done

{
    echo
    echo "Switches compared      : ${#SWITCHES[@]}"
    echo "Switches with changes  : $SWITCHES_WITH_DIFFS"
    for SW in ${ONLY_BEFORE[@]+"${ONLY_BEFORE[@]}"}; do
        echo "MISSING AFTER  $SW (in before report only, not compared)"
    done
    for SW in ${ONLY_AFTER[@]+"${ONLY_AFTER[@]}"}; do
        echo "NEW IN AFTER   $SW (in after report only, not compared)"
    done
} >> "$RUN_SUMMARY"

{
    cat <<EOF
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>NX-OS Before/After Comparison - all switches</title>
<style>
body { max-width: 960px; margin: 32px auto; padding: 0 24px 48px; color: #1f2328; font: 16px/1.6 sans-serif; }
h1, h2 { color: #1f3864; }
table { width: 100%; border-collapse: collapse; }
th, td { text-align: left; padding: 8px 10px; border: 1px solid #d1d9e0; }
th { background: #f6f8fa; }
pre { background: #f6f8fa; border: 1px solid #d1d9e0; border-radius: 6px; padding: 14px 16px; overflow-x: auto; }
</style>
</head>
<body>
<h1>NX-OS Before/After Comparison - all switches</h1>
<p>Before: $(printf '%s' "$BEFORE_REPORT" | escape_html)<br>After: $(printf '%s' "$AFTER_REPORT" | escape_html)</p>
<table>
<tr><th>Switch</th><th>Changed</th><th>Added</th><th>Removed</th><th>Total</th></tr>
EOF
    cat "$ROWS_FILE"
    echo "</table>"
    echo "<h2>Summary</h2>"
    echo "<pre>"
    escape_html < "$RUN_SUMMARY"
    echo "</pre>"
    cat <<'EOF'
</body>
</html>
EOF
} > "$RUN_HTML"

echo "Compared ${#SWITCHES[@]} switch(es); $SWITCHES_WITH_DIFFS with changes."
[ "${#ONLY_BEFORE[@]}" -gt 0 ] && echo "WARNING: in before report only: ${ONLY_BEFORE[*]}" >&2
[ "${#ONLY_AFTER[@]}" -gt 0 ] && echo "WARNING: in after report only: ${ONLY_AFTER[*]}" >&2
echo "Comparison report: $RUN_DIR"
echo "Text summary: $RUN_SUMMARY"
echo "HTML summary: $RUN_HTML"
