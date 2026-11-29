#!/bin/sh
# Prefetches the dictionary archives lindera's build scripts download, with curl (the system CA store), into the
# build cache lindera reads (LINDERA_BUILD_DICTIONARY_CACHE_DIR=<cache dir>); a cached archive whose MD5 matches is
# not downloaded again.
#
# Why: lindera downloads them from its build script with ureq + rustls, whose root list is webpki-roots (embedded, not the
# system store). lindera.dev's chain (GTS WE1 -> GTS Root R4 cross-signed by GlobalSign Root CA) fails there with
# "invalid peer certificate: UnknownIssuer" (reproduced with ureq 3.3.0, webpki-roots 1.0.12, rustls-webpki 0.103.17,
# every request), while curl and OpenSSL verify the same chain. Fixing the Rust client's roots is not ours to patch;
# the archives are pinned here by SHA-256 instead, so no build downloads them through that client.
#
# The cache subdirectory is <crate version>, plus "-fmt<N>" for lindera-dictionary versions that define
# DICTIONARY_FORMAT_VERSION (read from the crate's source, found with $CARGO metadata), so a version bump of the
# dictionary crate needs no change here.
#
# usage: [CARGO='cargo +toolchain'] lindera-prefetch.sh <Cargo.lock> <cache dir> <workspace dir>
set -eu
lock=$1 dir=$2 workspace=$3
: "${CARGO:=cargo}"
version_of() { awk -v n="name = \"$1\"" '$0 == n {getline; gsub(/[^0-9.]/, "", $0); print; exit}' "$lock"; }
manifest=$(cd "$workspace" && $CARGO metadata --locked --format-version 1 \
  | grep -o '"manifest_path":"[^"]*lindera-dictionary-[0-9][^"]*"' | head -n 1 | cut -d'"' -f4)
fmt=""
if [ -n "$manifest" ]; then
  n=$(grep -rhE 'const DICTIONARY_FORMAT_VERSION: *u[0-9]+ *= *[0-9]+' "$(dirname "$manifest")/src" 2>/dev/null \
    | head -n 1 | sed 's/.*= *\([0-9][0-9]*\).*/\1/')
  [ -z "$n" ] || fmt="-fmt$n"
fi
fetch() { # crate file sha256
  version=$(version_of "$1")
  [ -n "$version" ] || { echo "lindera-prefetch: $1 is not in $lock, skipped"; return 0; }
  version="$version$fmt"
  mkdir -p "$dir/$version"
  curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 --retry 0 \
    "https://lindera.dev/$2" -o "$dir/$version/$2"
  echo "$3  $dir/$version/$2" | sha256sum --check --status \
    || { echo "lindera-prefetch: $2 does not match its pinned SHA-256" >&2; exit 1; }
  echo "lindera-prefetch: $2 for $1 $version"
}
fetch lindera-ipadic mecab-ipadic-2.7.0-20250920.tar.gz a7ba9f645ffe7094e56ae1c4a81d100df8fbb1e28bbe1792622e9728e162db3d
fetch lindera-ko-dic mecab-ko-dic-2.1.1-20180720.tar.gz 702ced21c6167e9d9aebc674ab5ee54af58d4443975f2940d37d0567c020591a
fetch lindera-cc-cedict CC-CEDICT-MeCab-0.1.0-20200409.tar.gz ed3cf9e3ec8a80647f0ec783dc09dad43b8ccad2e994f5eab6ff13a41d0916c8
