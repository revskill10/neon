#!/bin/bash
# Every extension a company database creates (saas-poc packages/db/src/company-extensions.ts, COMPANY_EXTENSIONS) run
# through its own SQL regression tests on Postgres from a compute image (hb/ext-regress.sh). The tests come from:
# - pgvector: the image's own pgvector-src build stage, after our patches;
# - contrib: the commit vendor/postgres-<v> names, read from HB_VENDOR_SRC (default: the main checkout's vendor/);
# - pg_search: an exported pg_regress directory (hb/paradedb-regress.sh), when PARADEDB_TESTS names one.
#   hb/pg19-ext-checks.sh <image> [out dir]          (Postgres 19: PG=v19, the default)
set -u
cd "$(dirname "$0")/.."
I=${1:?the compute image, e.g. compute-neon-v19:43e9d56e6}; O=${2:-D:/tmp/ext19}; v=${PG:-v19}
src="${HB_VENDOR_SRC:-$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/vendor}"
export MSYS_NO_PATHCONV=1
rm -rf "$O"; mkdir -p "$O/src"
# A Makefile variable's value as make reads it: continuation lines joined, only that variable's own line
mkvar() {
  awk -v v="$2" '
    { if (cont) line = line " " $0; else line = $0 }
    /\\$/ { sub(/\\$/, "", line); cont = 1; next }
    { cont = 0; if (index(line, v) == 1) { rest = substr(line, length(v) + 1); if (rest ~ /^[ \t]*:?=/) { sub(/^[ \t]*:?=[ \t]*/, "", rest); print rest; exit } } }
  ' "$1"
}
# A module's REGRESS list as make expands it: each $(VAR) replaced by its value in the same Makefile; a list computed
# from the tests folder (pgvector's $(patsubst test/sql/%.sql,%,$(TESTS))) read as that folder's sorted .sql files ($2)
regress() {
  local value word; value=$(mkvar "$1" REGRESS)
  case "$value" in *'$(patsubst'*|*'$(wildcard'*) ls "$2/sql" | sed 's/\.sql$//' | sort | tr '\n' ' '; return;; esac
  for word in $value; do
    case "$word" in '$('*')') mkvar "$1" "${word:2:${#word}-3}" | tr '\n' ' ';; *) printf '%s ' "$word";; esac
  done
}
# A module's --temp-config file (pg_regress REGRESS_OPTS), found in its own folder ($2)
tempconf() {
  local opts; opts=$(mkvar "$1" REGRESS_OPTS)
  case "$opts" in *--temp-config*) local f=${opts#*--temp-config}; f=$(echo $f | cut -d' ' -f1); echo "$2/$(basename "$f")";; esac
}
# Contrib: each module's tests at the vendored commit, with its own test config
for m in pg_stat_statements pg_trgm pgcrypto uuid-ossp btree_gin hstore; do
  mkdir -p "$O/src/$m" && git -C "$src/postgres-$v" -c core.autocrlf=false archive "$(git rev-parse "HEAD:vendor/postgres-$v")" "contrib/$m" | tar -x -C "$O/src/$m" --strip-components=2
  echo "== $m: $(SERVER_CONF=$(tempconf "$O/src/$m/Makefile" "$O/src/$m") bash hb/ext-regress.sh "$I" "$O/src/$m" "$O/$m" "$(regress "$O/src/$m/Makefile" "$O/src/$m")" | tail -1)"
done
# pgvector: the tests of the source the image built, patches applied
bash hb/local.sh compute "$v" pgvector-src > "$O/pgvector-src.log" 2>&1 && tag=$(tail -1 "$O/pgvector-src.log") && \
  docker create --name hb-pgvector-src "$tag" >/dev/null && docker cp hb-pgvector-src:/ext-src/pgvector-src "$O/src/pgvector" && \
  docker rm hb-pgvector-src >/dev/null && docker rmi "$tag" >/dev/null
if [ -d "$O/src/pgvector/test" ]; then
  echo "== pgvector: $(LOAD=vector bash hb/ext-regress.sh "$I" "$O/src/pgvector/test" "$O/pgvector" "$(regress "$O/src/pgvector/Makefile" "$O/src/pgvector/test")" | tail -1)"
else
  echo "== pgvector: its sources were not found in the image's pgvector-src stage (see $O/pgvector-src.log)"
fi
# pg_search through the same harness
[ -n "${PARADEDB_TESTS:-}" ] && echo "== pg_search: $(bash hb/paradedb-regress.sh "$I" "$PARADEDB_TESTS" "$O/pg_search" | tail -1)"
echo done
