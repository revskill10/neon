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
regress() { sed -n '/^REGRESS[ \t]*=/,/[^\\]$/p' "$1" | sed 's/^REGRESS[ \t]*=//; s/\\$//' | tr '\n' ' '; }
# Contrib: each module's tests at the vendored commit; pg_stat_statements needs itself preloaded
for m in pg_stat_statements pg_trgm pgcrypto uuid-ossp btree_gin hstore; do
  mkdir -p "$O/src/$m" && git -C "$src/postgres-$v" -c core.autocrlf=false archive "$(git rev-parse "HEAD:vendor/postgres-$v")" "contrib/$m" | tar -x -C "$O/src/$m" --strip-components=2
  pre=""; [ "$m" = pg_stat_statements ] && pre=pg_stat_statements
  echo "== $m: $(PRELOAD=$pre bash hb/ext-regress.sh "$I" "$O/src/$m" "$O/$m" "$(regress "$O/src/$m/Makefile")" | tail -1)"
done
# pgvector: the tests of the source the image built, patches applied
bash hb/local.sh compute "$v" pgvector-src > "$O/pgvector-src.log" 2>&1 && tag=$(tail -1 "$O/pgvector-src.log") && \
  docker create --name hb-pgvector-src "$tag" >/dev/null && docker cp hb-pgvector-src:/ext-src/pgvector-src "$O/src/pgvector" && \
  docker rm hb-pgvector-src >/dev/null && docker rmi "$tag" >/dev/null
if [ -d "$O/src/pgvector/test" ]; then
  echo "== pgvector: $(LOAD=vector bash hb/ext-regress.sh "$I" "$O/src/pgvector/test" "$O/pgvector" "$(regress "$O/src/pgvector/Makefile" | sed 's/--[^ ]*//g')" | tail -1)"
else
  echo "== pgvector: its sources were not found in the image's pgvector-src stage (see $O/pgvector-src.log)"
fi
# pg_search through the same harness
[ -n "${PARADEDB_TESTS:-}" ] && echo "== pg_search: $(bash hb/paradedb-regress.sh "$I" "$PARADEDB_TESTS" "$O/pg_search" | tail -1)"
echo done
