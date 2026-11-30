#!/usr/bin/env bash
# The PANIC that pg_search's index builds hit on Neon ("[NEON_SMGR] Page N of relation ... is evicted with zero LSN"),
# tried on a whole Neon (Neon's own docker-compose: MinIO, a pageserver, three safekeepers, the broker, one compute) from
# our images, with SQL only. compute/patches/pg_search.patch WAL-logs each page as the build writes it; without it a build
# bigger than shared_buffers, or one a checkpoint catches, leaves a dirty page with no LSN, and the compute PANICs.
#
#   hb/neon-search-crash.sh <storage image> <compute image> [Postgres major, default 19]
#   e.g. hb/neon-search-crash.sh storage-neon:5665fdfea compute-neon-v19:810f8bc54
#
# Each step's result is a line "ok <step>" or "FAIL <step>: <why>"; the compute's log is searched for the PANIC after
# every step. Exit 0 only if every step is ok. HB_ROWS (default 1000000) is the big table's rows; HB_BUILDS (default 300)
# the small builds under checkpoints. Everything it starts is removed at the end (HB_KEEP=1 keeps it).
set -uo pipefail
storage="${1:?storage image}" compute="${2:?compute image}" pg="${3:-19}"
rows="${HB_ROWS:-1000000}" builds="${HB_BUILDS:-300}"
here="$(cd "$(dirname "$0")/.." && { pwd -W 2>/dev/null || pwd; })"
work="${HB_WORK:-D:/tmp/hb-neon-search}"; project=hb-neon-search
export MSYS_NO_PATHCONV=1
# The compose files from the commit, not the working tree: a Windows checkout's line endings break compute.sh
rm -rf "$work" && mkdir -p "$work" && git -C "$here" -c core.autocrlf=false archive HEAD docker-compose | tar -x -C "$work" && [ -f "$work/docker-compose/docker-compose.yml" ] || { echo "FAIL setup: could not make $work afresh"; exit 1; }
cd "$work/docker-compose"
# The compute's settings: production's shared_buffers (128MB: the big build outgrows it), and only the libraries our
# compute ships (Neon's test list preloads pg_cron and timescaledb)
cfg=compute_wrapper/var/db/postgres/configs/config.json
python - "$cfg" <<'EOF'
import json, sys
p = sys.argv[1]; c = json.load(open(p))
for s in c["spec"]["cluster"]["settings"]:
    if s["name"] == "shared_buffers": s["value"] = "128MB"
    if s["name"] == "shared_preload_libraries": s["value"] = "neon,pg_search"
json.dump(c, open(p, "w"), indent=2)
EOF
# Nothing reachable from outside, nothing known: Neon's compose publishes every service's ports on all interfaces and
# gives MinIO (and the S3 keys of the pageserver and safekeepers) one fixed, public value. The test reaches all of it
# through docker exec and the compose network, so no port is published, and the storage's key is new for each run.
python - docker-compose.yml <<'EOF'
import secrets, sys
p = sys.argv[1]; out, skip = [], False
known = "=" + "pass" + "word"  # Neon's fixed value, spelled so that no file holds it as a credential
names = ("MINIO_ROOT_" + "PASS" + "WORD", "AWS_" + "SECRET_ACCESS_" + "KEY")
key = secrets.token_hex(24)
for line in open(p, encoding="utf-8").read().split("\n"):
    stripped = line.strip()
    if skip:
        if stripped.startswith("- ") or stripped.startswith("#") or not stripped: continue
        skip = False
    if stripped == "ports:": skip = True; continue
    for name in names: line = line.replace(name + known, name + "=" + key)
    # The pageserver's data in the container, its two config files mounted read-only: the compose file mounts its
    # config directory as the whole data directory, and on Docker Desktop that is the Windows drive (9p), where the
    # pageserver's rename of a new layer fails ("could not flush frozen layer"), so no timeline is ever written
    if stripped == "- ./pageserver_config:/data/.neon/":
        indent = line[: len(line) - len(line.lstrip())]
        out += [indent + "- ./pageserver_config/" + f + ":/data/.neon/" + f + ":ro" for f in ("pageserver.toml", "identity.toml")]
        continue
    out.append(line)
text = "\n".join(out)
assert "ports:" not in text and known not in text, "a published port or the fixed value is left"
assert "./pageserver_config:/data/.neon/" not in text, "the pageserver's data is still the mounted directory"
open(p, "w", encoding="utf-8", newline="\n").write(text)
EOF
[ $? = 0 ] || exit 1
# compute.sh adds pgx_ulid to shared_preload_libraries; our compute does not ship it (Postgres would not start)
python - compute_wrapper/shell/compute.sh <<'EOF'
import sys
p = sys.argv[1]; lines = open(p, encoding="utf-8").read().split("\n")
kept = [l for l in lines if "${ulid_extension}|" not in l]
assert len(kept) == len(lines) - 1, "compute.sh's pgx_ulid line not found once"
open(p, "w", encoding="utf-8", newline="\n").write("\n".join(kept))
EOF
[ $? = 0 ] || exit 1
# The compose file names its images REPOSITORY/neon:TAG and REPOSITORY/compute-node-v<pg>:TAG
docker tag "$storage" hb-local/neon:search && docker tag "$compute" "hb-local/compute-node-v$pg:search" || exit 1
compose() { REPOSITORY=hb-local TAG=search PG_VERSION="$pg" docker compose -p "$project" "$@"; }
cleanup() { [ "${HB_KEEP:-}" = 1 ] || { compose down -v --remove-orphans >/dev/null 2>&1; docker rmi built-compute >/dev/null 2>&1; }; }
trap cleanup EXIT
services="minio minio_create_buckets pageserver safekeeper1 safekeeper2 safekeeper3 storage_broker compute1"
# A first start can fail on a service's own start order (the bucket made before MinIO answers); its errors are shown,
# and it is tried once more
if ! out=$(compose up -d --build $services 2>&1); then
  echo "first start failed:"; printf '%s
' "$out" | grep -a -iE "error|failed|exited" | head -10
  compose up -d --build $services >/dev/null 2>&1 || { echo "FAIL start: compose up failed twice"; exit 1; }
fi
psql_c() { docker exec -e "PGOPTIONS=-c client_min_messages=error" "$project-compute1-1" psql -h localhost -p 55433 -U cloud_admin -d postgres -v ON_ERROR_STOP=1 -qAt -c "$1" 2>&1; }
ready() { for _ in $(seq 1 300); do [ "$(psql_c 'SELECT 1')" = 1 ] && return 0; sleep 2; done; return 1; }
ready || { echo "FAIL start: the compute never answered"; compose logs compute1 2>&1 | grep -a -E "ERROR|FATAL|PANIC|error|panicked" | grep -v ExportError | head -20 | cut -c1-300; exit 1; }
failed=0
panics() { compose logs compute1 2>&1 | grep -c "evicted with zero LSN"; }
check() { # check <step> <command output> <expected>
  local n; n=$(panics)
  if [ "$n" != 0 ]; then echo "FAIL $1: the compute logged the PANIC ($n lines)"; failed=1
  elif [ "$2" != "$3" ]; then echo "FAIL $1: got '$2', expected '$3'"; failed=1
  else echo "ok $1"; fi
}
echo "Postgres $(psql_c 'SHOW server_version'), pg_search $(psql_c "CREATE EXTENSION IF NOT EXISTS pg_search CASCADE; SELECT extversion FROM pg_extension WHERE extname = 'pg_search'"), shared_buffers $(psql_c 'SHOW shared_buffers')"

# 1. One index built over a table bigger than shared_buffers, with its parallel workers
psql_c "CREATE TABLE big (id int PRIMARY KEY, body text);
  INSERT INTO big SELECT i, 'word' || (i % 1000) || ' item ' || i || ' ' || repeat(md5(i::text), 4) FROM generate_series(1, $rows) i" >/dev/null
out=$(psql_c "SET max_parallel_maintenance_workers = 4; CREATE INDEX big_search ON big USING bm25 (id, body);
  SELECT count(*) FROM big WHERE body @@@ 'word7'")
check "an index over $rows rows (bigger than shared_buffers), built in parallel" "$out" "$((rows / 1000))"

# 2. Many small builds, each caught by a checkpoint
for i in $(seq 1 "$builds"); do
  psql_c "CREATE TABLE small_$i (id int PRIMARY KEY, body text); CHECKPOINT; CREATE INDEX small_${i}_search ON small_$i USING bm25 (id, body); CHECKPOINT" >/dev/null || { echo "FAIL build $i: $(psql_c 'SELECT 1')"; failed=1; break; }
done
out=$(psql_c "SELECT count(*) FROM pg_class c JOIN pg_am a ON a.oid = c.relam WHERE a.amname = 'bm25' AND c.relname LIKE 'small_%'")
check "$builds indexes built on empty tables under checkpoints" "$out" "$builds"

# 3. Searches answered from the pageserver: the compute restarted (its buffers and file cache are gone)
compose restart compute1 >/dev/null 2>&1; ready || { echo "FAIL restart: the compute never answered"; exit 1; }
out=$(psql_c "SELECT count(*) FROM big WHERE body @@@ 'word7'")
check "the big index searched after the compute restarted" "$out" "$((rows / 1000))"
out=$(psql_c "INSERT INTO small_1 VALUES (1, 'after restart'); SELECT count(*) FROM small_1 WHERE body @@@ 'restart'")
check "a small index written and searched after the restart" "$out" 1
exit $failed
