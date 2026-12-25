#!/bin/bash

# Starts a child, which starts a grandchild. Each keeps writing to its own file in the folder
# it's given, for as long as it's alive.
generation="${2:-1}"

if [ "$generation" -lt 3 ]; then
  "$0" "$1" $((generation + 1)) &
fi

while true; do
  printf '.' >>"$1/$generation"
  sleep 0.05
done
