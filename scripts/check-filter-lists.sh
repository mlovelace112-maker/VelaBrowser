#!/bin/bash
# Checks that Vela's bundled ad-blocking lists (Vela/FilterLists) convert
# and compile with WebKit. Run on a Mac: ./scripts/check-filter-lists.sh
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
swiftc -O -o "$OUT/filter-list-check" \
  Vela/Privacy/FilterListConverter.swift scripts/filter-list-check/main.swift
"$OUT/filter-list-check" Vela/FilterLists/easylist.txt Vela/FilterLists/easyprivacy.txt Vela/FilterLists/fanboy-annoyance.txt
