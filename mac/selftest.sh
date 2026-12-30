#!/bin/sh
# Optional self-test after build.sh: runs the made-up sidebar in four parts at the same time, about a minute.
# Touches nothing of OpenBot. Prints every check that went wrong, then "all N right" only when each part ran to its end.
W="${TMPDIR:-/tmp/}sidebar-pins-build"; bad=0; right=0; all=0
for k in 1 2 3 4; do
  rm -f "$W/test-$k.txt"; "$W/Self Test.app/Contents/MacOS/Self Test" --part $k/4 --out "$W/test-$k.txt" > "$W/test-$k.err" 2>&1 &
  eval "p$k=$!"
done
for k in 1 2 3 4; do
  eval "wait \$p$k" || bad=1
  if [ ! -s "$W/test-$k.txt" ]; then echo "part $k did not finish"; tail -5 "$W/test-$k.err"; bad=1; continue; fi
  grep -v "^ok " "$W/test-$k.txt" | sed '$d'
  set -- $(tail -1 "$W/test-$k.txt")      # "12 of 13 right, 119 in all"
  right=$((right + $1)); all=$5
done
if [ $bad = 0 ] && [ "$all" -gt 0 ] && [ $right = "$all" ]; then echo "all $all right"; else echo "WRONG: only $right of $all right"; exit 1; fi
