#!/bin/bash
# An extension's own SQL regression tests against Postgres from a compute image, as pg_regress runs them: psql with
# -X -a -q, the tests in their REGRESS order in one database, C locale, PGTZ=PST8PDT, PGDATESTYLE "Postgres, MDY" and
# intervalstyle postgres_verbose (pg_regress's own environment);
# each output compared with the extension's expected file on the host, blank lines and spacing ignored.
#
#   hb/ext-regress.sh <image> <tests dir with sql/ and expected/> <out dir> "<tests in order>" [options]
# Options as environment:
#   LOAD="vector hstore"   extensions created first (pg_regress --load-extension)
#   PRELOAD=pg_search      shared_preload_libraries
#   VERBOSITY=terse        psql's VERBOSITY (default: psql's own)
#   QUIET_NOTICES=1        client_min_messages=warning (pgrx's runner does this)
#   SERVER_CONF=<file>     a pg_regress --temp-config file: each `name = value` line becomes a server setting
# The server sets neon.privileged_role_name, as a Neon compute does (Neon's patched extension scripts read it; the
# neon library that defines it is not loaded, so it is a placeholder setting).
# Writes <out>/results/<test>.out, <out>/fails.txt and <out>/summary.txt (pass=N fail=N).
set -u
I=${1:?the compute image}; R=${2:?the tests directory}; O=${3:?the output directory}; TESTS=${4:?the tests, in order}
N="hb-ext-regress-$$"
export MSYS_NO_PATHCONV=1
rm -rf "$O"; mkdir -p "$O/results"
docker rm -f "$N" >/dev/null 2>&1
preload=${PRELOAD:+-c shared_preload_libraries=$PRELOAD}
# A --temp-config file's settings, as -c options (quotes around a value dropped)
if [ -n "${SERVER_CONF:-}" ]; then
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue;; esac
    name=$(printf '%s' "${line%%=*}" | tr -d ' '); value=$(printf '%s' "${line#*=}" | sed "s/^ *//; s/ *$//; s/^'//; s/'$//")
    preload="$preload -c $name=$value"
  done < "$SERVER_CONF"
fi
docker run -d --name "$N" --entrypoint sh "$I" -c "mkdir -p /tmp/pg; initdb -D /tmp/pg/data -U postgres --auth=trust --locale=C --encoding=UTF8 >/tmp/pg/init.log 2>&1 && exec postgres -D /tmp/pg/data $preload -c neon.privileged_role_name=postgres -c listen_addresses=localhost -c max_connections=200" >/dev/null
for _ in $(seq 1 60); do docker exec "$N" pg_isready -h localhost -U postgres >/dev/null 2>&1 && break; sleep 2; done
docker exec "$N" createdb -h localhost -U postgres regression
for e in ${LOAD:-}; do docker exec "$N" psql -X -q -h localhost -U postgres -d regression -c "CREATE EXTENSION IF NOT EXISTS \"$e\" CASCADE" >/dev/null; done
docker exec "$N" mkdir -p /tmp/rg
# The whole tests directory: sql/ and what the tests read beside it (data/, common/ …)
docker cp "$R/." "$N:/tmp/rg/"
# pg_regress makes results/ beside the tests before running them (pgvector's copy test writes there)
docker exec "$N" mkdir -p /tmp/rg/results
opts="-X -a -q${VERBOSITY:+ -v VERBOSITY=$VERBOSITY}"
# pg_regress sets the interval style through PGOPTIONS (libpq reads no PGINTERVALSTYLE)
pgoptions="-c intervalstyle=postgres_verbose${QUIET_NOTICES:+ -c client_min_messages=warning}"
for t in $TESTS; do
  docker exec -w /tmp/rg -e "PGOPTIONS=$pgoptions" -e PGTZ=PST8PDT -e "PGDATESTYLE=Postgres, MDY" -e LC_MESSAGES=C "$N" \
    sh -c "psql $opts -h localhost -U postgres -d regression < sql/$t.sql 2>&1" > "$O/results/$t.out" 2>&1
done
docker rm -f "$N" >/dev/null
pass=0; fail=0; : > "$O/fails.txt"
for t in $TESTS; do
  # pg_regress accepts an alternative expected file (<test>_1.out …): any one matching passes
  ok=0; for e in "$R/expected/$t.out" "$R"/expected/"$t"_[0-9].out; do [ -f "$e" ] && diff -q -w -B "$e" "$O/results/$t.out" >/dev/null 2>&1 && ok=1; done
  if [ $ok = 1 ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "$t" >> "$O/fails.txt"; fi
done
echo "pass=$pass fail=$fail" | tee "$O/summary.txt"
