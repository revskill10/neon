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
# Each module's REGRESS and REGRESS_OPTS as GNU make evaluates them, in Neon's build-tools image (named as hb/local.sh
# names it): the module Makefile's own assignments, with the compute image's build flags (with_zlib …, from its PGXS
# Makefile.global), run in the tests folder so a list computed from it ($(wildcard test/sql/*.sql)) comes out right
tools="ghcr.io/revskill10/build-tools:$(cat build-tools/Dockerfile build-tools/package.json build-tools/package-lock.json $(find build-tools/patches -type f | sort) | sha256sum | cut -c1-40)-bookworm"
docker run --rm --entrypoint sh "$I" -c 'grep -E "^with_[a-z_0-9]+[[:space:]]*=[^\\]*$" "$(pg_config --pkglibdir)/pgxs/src/Makefile.global"' > "$O/with.mk"
makevar() {  # <module dir> <variable>
  cp "$O/with.mk" "$1/.hb-with.mk"
  awk '{ line = cont ? line " " $0 : $0 } /\\$/ { sub(/\\$/, "", line); cont = 1; next } { cont = 0 }
       line ~ /^[A-Za-z_][A-Za-z0-9_]*[ \t]*[:+?]?=/ { print line }' "$1/Makefile" > "$1/.hb-vars.mk"
  printf 'hb-print:\n\t@echo $(%s)\n' "$2" > "$1/.hb-print.mk"
  docker run --rm -v "$1:/m" -w /m --entrypoint make "$tools" -s -f .hb-with.mk -f .hb-vars.mk -f .hb-print.mk hb-print 2>/dev/null
  rm -f "$1/.hb-with.mk" "$1/.hb-vars.mk" "$1/.hb-print.mk"
}
regress() { makevar "$1" REGRESS | tr ' ' '\n' | sed 's|^test/sql/||; s|\.sql$||' | grep -v '^$' | tr '\n' ' '; }
# A module's --temp-config file, from its REGRESS_OPTS, found in its own folder
tempconf() {
  local opts; opts=$(makevar "$1" REGRESS_OPTS)
  case "$opts" in *--temp-config*) local f=${opts#*--temp-config}; f=$(echo $f | cut -d' ' -f1); echo "$1/$(basename "$f")";; esac
}
# Contrib: each module's tests at the vendored commit, with its own test config
for m in pg_stat_statements pg_trgm pgcrypto uuid-ossp btree_gin hstore; do
  mkdir -p "$O/src/$m" && git -C "$src/postgres-$v" -c core.autocrlf=false archive "$(git rev-parse "HEAD:vendor/postgres-$v")" "contrib/$m" | tar -x -C "$O/src/$m" --strip-components=2
  echo "== $m: $(SERVER_CONF=$(tempconf "$O/src/$m") bash hb/ext-regress.sh "$I" "$O/src/$m" "$O/$m" "$(regress "$O/src/$m")" | tail -1)"
done
# pgvector: the tests of the source the image built, patches applied
bash hb/local.sh compute "$v" pgvector-src > "$O/pgvector-src.log" 2>&1 && tag=$(tail -1 "$O/pgvector-src.log") && \
  docker create --name hb-pgvector-src "$tag" >/dev/null && docker cp hb-pgvector-src:/ext-src/pgvector-src "$O/src/pgvector" && \
  docker rm hb-pgvector-src >/dev/null && docker rmi "$tag" >/dev/null
if [ -d "$O/src/pgvector/test" ]; then
  echo "== pgvector: $(LOAD=vector bash hb/ext-regress.sh "$I" "$O/src/pgvector/test" "$O/pgvector" "$(regress "$O/src/pgvector")" | tail -1)"
else
  echo "== pgvector: its sources were not found in the image's pgvector-src stage (see $O/pgvector-src.log)"
fi
# pg_search through the same harness
[ -n "${PARADEDB_TESTS:-}" ] && echo "== pg_search: $(bash hb/paradedb-regress.sh "$I" "$PARADEDB_TESTS" "$O/pg_search" | tail -1)"
echo done
