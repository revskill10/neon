#!/usr/bin/env bash
# Builds and tests this fork on this machine, in Neon's build-tools image (the one CI builds images with), so a change
# is checked here and a push needs no CI run (the plan's minutes are scarce). Cargo's target directory and registry live
# in named Docker volumes, so a second run compiles only what changed.
#
#   hb/local.sh headers                 installs the Postgres headers the Rust crates build against (once)
#   hb/local.sh check <crate>...        cargo check of those crates
#   hb/local.sh test <crate>... [-- <cargo test arguments>]   cargo test of those crates
#   hb/local.sh clippy <crate>...       cargo clippy of those crates, warnings as errors
#   hb/local.sh ext                     builds Postgres 17 and the Neon extension against it (pgxn/neon)
#   hb/local.sh compute <v17|v19> [target]  the compute image from the commit (see below)
#   hb/local.sh pytest <pytest arguments>   builds what the Python tests run (the binaries with cargo's testing
#                                       feature, Postgres 17 and its extensions), shows the installed neon.so beside
#                                       the newest pgxn/neon sources, and runs those tests (test_runner)
#   hb/local.sh pg-search               builds the compute's pg_search (compute/compute-node.Dockerfile, its stage
#                                       pg-search-build: Neon's Postgres 17 and compute/patches/pg_search.patch) from
#                                       this commit, as the hb images workflow builds the compute, and tags it
#                                       pg-search-neon:<commit>; its /usr/local/pgsql/lib/pg_search.so put in the
#                                       pinned compute is a compute with the patch, for the platform's Neon Docker tests
#
# HB_LOCAL_MEMORY (default 7g) caps the container; HB_LOCAL_JOBS (default 4) caps cargo's jobs.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="$(cat build-tools/Dockerfile build-tools/package.json build-tools/package-lock.json $(find build-tools/patches -type f | sort) | sha256sum | cut -c1-40)-bookworm"
image="ghcr.io/revskill10/build-tools:$tag"
here="$(pwd -W 2>/dev/null || pwd)"
# Each named volume and where it is mounted: cargo's target and registry, Postgres's build and install trees, the
# Python tests' virtualenv and output (Postgres's Unix sockets don't work on a Windows mount)
target=/target registry=/home/nonroot/.cargo/registry pg_build=/pg-build pg_install=/pg-install
venvs=/home/nonroot/.cache/pypoetry test_output=/test-output
volumes=(-v "hb-neon-target:$target" -v "hb-neon-cargo-registry:$registry" -v "hb-neon-pg-build:$pg_build"
  -v "hb-neon-pg-install:$pg_install" -v "hb-neon-poetry:$venvs" -v "hb-neon-test-output:$test_output")
docker_run() { MSYS_NO_PATHCONV=1 docker run --rm "$@"; }
run() {
  # New volumes are root's; the image builds as its own user, which then owns all it writes below their roots
  docker_run -u 0 "${volumes[@]}" "$image" chown "$(docker_run "$image" id -u):$(docker_run "$image" id -g)" \
    "$target" "$registry" "$pg_build" "$pg_install" "$venvs" "$test_output"
  # Postgres's build tree is also the repository's build/: libs/walproposer's build.rs links the walproposer-lib that
  # the Makefile builds in BUILD_DIR, and looks for it in <repository>/build/walproposer-lib only. It is /build too: the
  # pg_regress tests find pg_regress and its libraries beside the install tree (<POSTGRES_DISTRIB_DIR>/../build)
  docker_run --init --memory "${HB_LOCAL_MEMORY:-7g}" -w /src -v "$here:/src" "${volumes[@]}" -v "hb-neon-pg-build:/src/build" -v "hb-neon-pg-build:/build" \
    -e POSTGRES_INSTALL_DIR="$pg_install" -e CARGO_TARGET_DIR="$target" \
    -e CARGO_BUILD_JOBS="${HB_LOCAL_JOBS:-4}" -e CARGO_INCREMENTAL=1 \
    "$image" bash -c "git config --global --add safe.directory '*' && $1"
}
# The crates as -p flags; anything after -- goes to cargo as it is (cargo test's own arguments, such as --no-run)
crates() {
  local out="" rest=""
  while [ $# -gt 0 ]; do
    if [ "$1" = "--" ]; then shift; rest="$*"; break; fi
    out="$out -p $1"; shift
  done
  printf '%s %s' "$out" "$rest"
}
command="${1:-}"; shift || true
case "$command" in
  # We run Postgres 17 only; the Rust bindings (postgres_ffi) still read every version's headers, so the others get
  # their headers only (configure and install headers, nothing compiled)
  headers) run "make -s -j${HB_LOCAL_JOBS:-4} BUILD_DIR=$pg_build POSTGRES_INSTALL_DIR=$pg_install postgres-headers" ;;
  ext)     run "make -s -j${HB_LOCAL_JOBS:-4} BUILD_DIR=$pg_build POSTGRES_INSTALL_DIR=$pg_install POSTGRES_VERSIONS=v17 NEON_CARGO_ARTIFACT_TARGET_DIR=$target/debug neon-pg-ext-v17" ;;
  check)   run "cargo check --locked $(crates "$@")" ;;
  test)    run "cargo test --locked $(crates "$@")" ;;
  clippy)  run "cargo clippy --locked $(crates "$@") -- -D warnings" ;;
  # HB_PG (default 17) is the Postgres the tests run at; 18 is always built too (walproposer-lib builds against it on Peat)
  pytest)  pv=${HB_PG:-17}; vs="v17 v18"; [ "$pv" = 17 ] || vs="v17 v18 v$pv"
           run "make -s -j${HB_LOCAL_JOBS:-4} BUILD_DIR=$pg_build POSTGRES_INSTALL_DIR=$pg_install POSTGRES_VERSIONS='$vs' NEON_CARGO_ARTIFACT_TARGET_DIR=$target/debug CARGO_BUILD_FLAGS='--locked --features testing' all && ls -lt --time-style=full-iso \$($pg_install/v$pv/bin/pg_config --pkglibdir)/neon.so pgxn/neon/*.c | head -3 && poetry install --no-root -q && NEON_BIN=$target/debug POSTGRES_DISTRIB_DIR=$pg_install DEFAULT_PG_VERSION=$pv BUILD_TYPE=debug TEST_OUTPUT=$test_output poetry run pytest $*" ;;
  # From the commit itself, not the working tree: a Windows checkout's line endings break the build's shell scripts, and
  # Postgres is the commit vendor/postgres-v17 names (git archive leaves submodules out)
  pg-search)
    commit="$(git rev-parse --short=9 HEAD)"; context="$(mktemp -d)"; trap 'rm -rf "$context"' EXIT
    git -c core.autocrlf=false archive HEAD | tar -x -C "$context"
    mkdir -p "$context/vendor/postgres-v17" && git -C vendor/postgres-v17 -c core.autocrlf=false archive "$(git rev-parse HEAD:vendor/postgres-v17)" | tar -x -C "$context/vendor/postgres-v17"
    docker build --target pg-search-build --build-arg PG_VERSION=v17 --build-arg EXTENSIONS=hb --build-arg DEBIAN_VERSION=bookworm \
      -t "pg-search-neon:$commit" -f "$context/compute/compute-node.Dockerfile" "$context"
    echo "pg-search-neon:$commit" ;;
  # The compute image of one Postgres version, from the commit (as pg-search above). The version's Postgres comes from the
  # submodule checkout HB_VENDOR_SRC/postgres-<v> (default: the main checkout's vendor/; this worktree's submodules are
  # not initialised), at the commit vendor/postgres-<v> names. HB_BUILD_JOBS caps cargo's jobs in the Rust layers (default 4).
  #   hb/local.sh compute v19 [target]   no target builds the final image (its last stage is unnamed); v17 or v19
  compute)
    v="${1:?version: v17 or v19}"; target="${2:-}"
    bash "$(dirname "$0")/tls-preflight.sh" "$image"
    commit="$(git rev-parse --short=9 HEAD)"; context="$(mktemp -d)"; trap 'rm -rf "$context"' EXIT
    src="${HB_VENDOR_SRC:-$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/vendor}"
    git -c core.autocrlf=false archive HEAD | tar -x -C "$context"
    mkdir -p "$context/vendor/postgres-$v" && git -C "$src/postgres-$v" -c core.autocrlf=false archive "$(git rev-parse "HEAD:vendor/postgres-$v")" | tar -x -C "$context/vendor/postgres-$v"
    # HB_PG_SEARCH_PG19_COMMIT builds v19's pg_search from another commit of our ParadeDB fork (a control without our
    # patch: its parent), tagged apart so it never passes for the pinned one
    name="compute-neon-$v:$commit${HB_PG_SEARCH_PG19_COMMIT:+-pg-search-${HB_PG_SEARCH_PG19_COMMIT:0:9}}"
    docker build ${target:+--target "$target"} --build-arg PG_VERSION="$v" --build-arg EXTENSIONS=hb --build-arg DEBIAN_VERSION=bookworm       --build-arg CARGO_BUILD_JOBS="${HB_BUILD_JOBS:-4}" ${HB_PG_SEARCH_PG19_COMMIT:+--build-arg PG_SEARCH_PG19_COMMIT="$HB_PG_SEARCH_PG19_COMMIT"} -t "$name" -f "$context/compute/compute-node.Dockerfile" "$context"
    echo "$name" ;;
  # The storage image (pageserver, safekeeper, storage broker and controller; Postgres 17 and 19 for WAL redo), as the hb
  # images workflow builds it, from the commit, on our build-tools image; every vendor tree goes in the context (the Rust
  # bindings read all versions' headers, and walproposer-lib builds against 18). HB_BUILD_JOBS caps cargo's jobs.
  storage)
    bash "$(dirname "$0")/tls-preflight.sh" "$image"
    commit="$(git rev-parse --short=9 HEAD)"; context="$(mktemp -d)"; trap 'rm -rf "$context"' EXIT
    src="${HB_VENDOR_SRC:-$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/vendor}"
    git -c core.autocrlf=false archive HEAD | tar -x -C "$context"
    for v in v14 v15 v16 v17 v18 v19; do
      mkdir -p "$context/vendor/postgres-$v" && git -C "$src/postgres-$v" -c core.autocrlf=false archive "$(git rev-parse "HEAD:vendor/postgres-$v")" | tar -x -C "$context/vendor/postgres-$v"
    done
    docker build --build-arg REPOSITORY=ghcr.io/revskill10 --build-arg IMAGE=build-tools --build-arg TAG="$tag" \
      --build-arg DEBIAN_VERSION=bookworm --build-arg GIT_VERSION="$commit" --build-arg BUILD_TAG=hb-local \
      --build-arg CARGO_BUILD_JOBS="${HB_BUILD_JOBS:-4}" -t "storage-neon:$commit" -f "$context/Dockerfile" "$context"
    echo "storage-neon:$commit" ;;
  *) sed -n '2,20p' "$0"; exit 1 ;;
esac
