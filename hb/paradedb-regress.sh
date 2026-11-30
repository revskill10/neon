#!/bin/bash
# ParadeDB's own SQL regression suite (pg_search/tests/pg_regress at hb/pg19, exported with LF endings) against Postgres
# 19 from our compute image, as pgrx's runner calls psql: setup first, then every test in order, terse, notices off.
#   hb/paradedb-regress.sh <image> <exported pg_regress dir> [out dir]
I=${1:?the compute image, e.g. compute-neon-v19:810f8bc54}; R=${2:?the exported pg_regress directory (git -c core.autocrlf=false archive hb/pg19 pg_search/tests/pg_regress)}; O=${3:-D:/tmp/paradedb19}
tests="setup $(ls "$R/sql" | sed 's/\.sql$//' | grep -v '^setup$' | tr '\n' ' ')"
PRELOAD=pg_search VERBOSITY=terse QUIET_NOTICES=1 EXTRA_DIRS=common exec bash "$(dirname "$0")/ext-regress.sh" "$I" "$R" "$O" "$tests"
