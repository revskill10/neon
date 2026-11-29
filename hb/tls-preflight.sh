#!/usr/bin/env bash
# Before a build downloads anything: every host the build fetches from must present a publicly trusted chain to a
# container. A TLS-intercepting proxy or VPN on the host (seen 2026-11-29: issuer "Zen Personal CA" for deb.debian.org
# for about a minute, with Cloudflare WARP and Zen running) makes rustup, cargo, curl or apt fail in whichever layer
# happens to download then, with "UnknownIssuer" or "unable to get local issuer certificate". This names the issuer
# and stops here instead.
set -euo pipefail
image="${1:?build-tools image}"
hosts="static.rust-lang.org index.crates.io static.crates.io deb.debian.org lindera.dev github.com pypi.org"
MSYS_NO_PATHCONV=1 docker run --rm "$image" bash -c '
  bad=0
  for h in '"$hosts"'; do
    out=$(echo | timeout 15 openssl s_client -connect "$h:443" -servername "$h" -verify_return_error 2>&1 || true)
    if echo "$out" | grep -q "Verification: OK"; then
      echo "tls-preflight: $h ok ($(echo "$out" | grep -m1 "^ 1 s:" | sed "s/^ 1 s://"))"
    else
      bad=1; echo "tls-preflight: $h FAILED: $(echo "$out" | grep -m1 -E "verify error|Verify return code: [1-9]" ) issuer: $(echo "$out" | grep -m1 -E "^ *1 s:|issuer=")" >&2
    fi
  done
  exit $bad'
