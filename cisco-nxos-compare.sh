#!/bin/bash
#
# cisco-nxos-compare.sh
# Compare a before report and an after report from the same Cisco NX-OS switch.
#
# Usage:
#   ./cisco-nxos-compare.sh [options] <before-report> <after-report>
#
# Options:
#   -s <switch>  Switch directory name to compare (required for report roots
#                containing multiple switches)
#   -o <directory> Output directory (default: ./nxos-comparison)
#   -h           Show help

set -u
umask 027

OUT_BASE="./nxos-comparison"
SWITCH_NAME=""

usage() {
    sed -n '3,16p' "$0"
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

if [ -n "$SWITCH_NAME" ]; then
    BEFORE_DIR="${BEFORE_REPORT}/${SWITCH_NAME}"
    AFTER_DIR="${AFTER_REPORT}/${SWITCH_NAME}"
else
    BEFORE_CHILDREN=("$BEFORE_REPORT"/*)
    AFTER_CHILDREN=("$AFTER_REPORT"/*)

    if [ -d "${BEFORE_REPORT}/" ]; then
        for CANDIDATE in "$BEFORE_REPORT"/*; do
            if [ -d "$CANDIDATE" ] && [ -d "${AFTER_REPORT}/$(basename "$CANDIDATE")" ]; then
                BEFORE_DIR="$CANDIDATE"
                AFTER_DIR="${AFTER_REPORT}/$(basename "$CANDIDATE")"
                SWITCH_NAME="$(basename "$CANDIDATE")"
                break
            fi
        done
    fi
fi

if [ -z "${BEFORE_DIR:-}" ] || [ -z "${AFTER_DIR:-}" ] ||
   [ ! -d "$BEFORE_DIR" ] || [ ! -d "$AFTER_DIR" ]; then
    echo "Could not locate the same switch directory in both report roots." >&2
    echo "Use -s <switch-directory-name> to select a specific switch." >&2
    exit 1
fi

if ! command -v diff >/dev/null 2>&1; then
    echo "diff is required but was not found in PATH." >&2
    exit 1
fi

TIMESTAMP="$(date '+%Y%m%d-%H%M%S')"
SAFE_SWITCH="$(printf '%s' "$SWITCH_NAME" | tr '/:*?\"<>|\\' '___________')"
COMPARE_DIR="${OUT_BASE}/${SAFE_SWITCH}-${TIMESTAMP}"
mkdir -p "$COMPARE_DIR" || {
    echo "Cannot create comparison directory: $COMPARE_DIR" >&2
    exit 1
}
COMPARE_DIR="$(cd "$COMPARE_DIR" && pwd)"

SUMMARY="${COMPARE_DIR}/summary.txt"
HTML_REPORT="${COMPARE_DIR}/comparison.html"

CHANGED_FILES=0
ADDED_FILES=0
REMOVED_FILES=0

{
    echo "Cisco NX-OS Before/After Comparison"
    echo "Generated : $(date '+%F %T %Z')"
    echo "Switch    : $SWITCH_NAME"
    echo "Before    : $BEFORE_DIR"
    echo "After     : $AFTER_DIR"
    echo "Report    : $COMPARE_DIR"
    echo
} > "$SUMMARY"

ALL_FILES="$(
    {
        cd "$BEFORE_DIR" && find . -type f -print
        cd "$AFTER_DIR" && find . -type f -print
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

escape_html() {
    sed \
        -e 's/&/\&amp;/g' \
        -e 's/</\&lt;/g' \
        -e 's/>/\&gt;/g'
}

{
    cat <<EOF
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>NX-OS Before/After Comparison - $SWITCH_NAME</title>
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
<tr><th>Switch</th><td>$SWITCH_NAME</td></tr>
<tr><th>Before</th><td>$BEFORE_DIR</td></tr>
<tr><th>After</th><td>$AFTER_DIR</td></tr>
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
        echo "<h2>$(basename "$DIFF")</h2>"
        echo "<pre class=\"diff\">"
        escape_html < "$DIFF"
        echo "</pre>"
    done

    cat <<'EOF'
</body>
</html>
EOF
} > "$HTML_REPORT"

echo "Comparison report: $COMPARE_DIR"
echo "Text summary: $SUMMARY"
echo "HTML summary: $HTML_REPORT"
