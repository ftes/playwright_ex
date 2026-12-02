#!/usr/bin/env bash
# Runs the command $1 once, its log without colours in /tmp/log. Exits 0 if it passed, 1 if it failed,
# and 2 if nothing was measured. A command with `mix test` passes only if its summary says that at least
# one test ran and none failed, was skipped or invalid (`Result: 1 passed, 5 excluded`, before Elixir 1.20
# `6 tests, 0 failures, 5 excluded`): so no summary (a compile error, a halt), no test, a skipped one and
# a failing `setup_all` are 2. Of any other command, such as a Node script, the exit status decides.
rc=0
bash -o pipefail -c "$1" > /tmp/log.raw 2>&1 || rc=$?
sed $'s/\e\\[[0-9;]*m//g' /tmp/log.raw > /tmp/log
if [[ $1 != *"mix test"* ]]; then exit $((rc != 0)); fi
kinds='([0-9]+ (doctest|test|property|properties)s?, )+'
if [[ $rc != 0 ]]; then
  if grep -Eq "^Failed: |^${kinds}[1-9][0-9]* failure" /tmp/log; then exit 1; else exit 2; fi
fi
if grep -Eq '^Result: [1-9][0-9]* passed( \([^)]*\))?(, [0-9]+ excluded)?$' /tmp/log; then exit 0; fi
old=$(grep -E "^${kinds}0 failures(, [0-9]+ excluded)?\$" /tmp/log) || exit 2
awk -F ', ' '{for (i = 1; i <= NF; i++) {split($i, part, " "); ran += part[2] == "excluded" ? -part[1] : part[1]}} END {exit ran > 0 ? 0 : 2}' <<< "$old"
