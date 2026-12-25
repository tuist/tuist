name=$1; secs=$2; out=$3; fail=$4; shift 4
n=$(wc -l < "$1"); pause=$(awk "BEGIN{print $secs/($n+1)}")
while IFS= read -r line; do sleep $pause; printf '%b\n' "$line"; done < "$1"
sleep $pause
if [ "$fail" = 1 ]; then printf '\033[31mFound 1 software design suggestion.\033[0m\n' >&2; exit 16; fi
cat "$@" | cksum > "$out"
