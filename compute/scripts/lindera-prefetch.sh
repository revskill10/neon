#!/bin/sh
# Prefetches the dictionary archives lindera's build scripts download, with curl (the system CA store), into the
# build cache lindera reads: $2/<lindera-dictionary version>/<archive>. Used with LINDERA_BUILD_DICTIONARY_CACHE_DIR=$2;
# a cached archive whose MD5 matches is not downloaded again.
#
# Why: lindera downloads them from its build script with ureq + rustls, whose root list is webpki-roots (embedded, not the
# system store). lindera.dev's chain (GTS WE1 -> GTS Root R4 cross-signed by GlobalSign Root CA) fails there with
# "invalid peer certificate: UnknownIssuer" (reproduced with ureq 3.3.0, webpki-roots 1.0.12, rustls-webpki 0.103.17,
# every request), while curl and OpenSSL verify the same chain. Fixing the Rust client's roots is not ours to patch;
# the archives are pinned here by SHA-256 instead, so no build downloads them through that client.
#
# usage: lindera-prefetch.sh <Cargo.lock> <cache dir>
set -eu
lock=$1 dir=$2
version=$(awk '/^name = "lindera-dictionary"$/ {getline; gsub(/[^0-9.]/, "", $0); print; exit}' "$lock")
[ -n "$version" ] || { echo "lindera-prefetch: no lindera-dictionary in $lock (nothing to prefetch)"; exit 0; }
mkdir -p "$dir/$version"
fetch() { # file sha256
  curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 --retry 0 \
    "https://lindera.dev/$1" -o "$dir/$version/$1"
  echo "$2  $dir/$version/$1" | sha256sum --check --status \
    || { echo "lindera-prefetch: $1 does not match its pinned SHA-256" >&2; exit 1; }
}
fetch mecab-ipadic-2.7.0-20250920.tar.gz a7ba9f645ffe7094e56ae1c4a81d100df8fbb1e28bbe1792622e9728e162db3d
fetch mecab-ko-dic-2.1.1-20180720.tar.gz 702ced21c6167e9d9aebc674ab5ee54af58d4443975f2940d37d0567c020591a
fetch CC-CEDICT-MeCab-0.1.0-20200409.tar.gz ed3cf9e3ec8a80647f0ec783dc09dad43b8ccad2e994f5eab6ff13a41d0916c8
echo "lindera-prefetch: dictionaries for lindera $version in $dir/$version"
