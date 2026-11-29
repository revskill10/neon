# hb/peat: our Neon fork on Peat

Upstream is Peat (D:\Projects\peat, Zabaca/peat, Apache-2.0), remote `peat`; branch `hb/peat` is peat/main plus our patches
(replayed from hb/main, merge-base 28487c348). Postgres 17.11 stays our company version (submodule `vendor/postgres-v17` is
revskill10/postgres REL_17_STABLE_hb; Peat's own v17 is 17.8). Build locally with `hb/local.sh`; no CI minutes.

Lock bumps (d1f53080c RustSec fixes; 95f9c6c96 and e9a91cfbf reqwest 0.12.9 and the AWS SDK pin) did not replay: they
conflict with Peat's Cargo.lock. Redone with `cargo update -p` for rustls, rustls-webpki, h2 (0.3 and 0.4), bytes, time and tar
(`cargo metadata --locked` passes). NOT yet compiled: run `hb/local.sh check` before trusting them. The reqwest 0.12.9 and
aws-sdk-s3 1.65.0 pin (AWS SDK default request checksums refuse Neon's streamed uploads) is NOT redone: redo it in hb/local.sh check.
Dropped: 72c3dce03 (Peat carries the same fix, commit 5a30b60c2).

## Move companies to Postgres 19, once, fresh rebuild (no dump/restore)

All four hold before any company moves:

1. **pg_search has a pg19 build.** `grep -n 'pg19' paradedb/pg_search/Cargo.toml` shows a `pg19` feature, and
   `.github/workflows/test-pg_search.yml` lists 19 in its matrix. Today the features stop at pg18.
2. **pgvector builds on 19.** pg_search needs it. In an image build, `make` of the pinned pgvector against vendor/postgres-v19
   succeeds and `CREATE EXTENSION vector` works; check the release notes name 19.
3. **plpgsql_check releases for 19.** `compute/compute-node.Dockerfile` has a v19 arm for it (today v18 only, 2.8.11), it builds,
   and `plpgsql_check_function` runs on our PL/pgSQL (authz_rls_settle).
4. **Peat's 19 compute passes our tests.** `hb/local.sh` with POSTGRES_VERSIONS=v19: the Neon Docker failure tests and the #9955
   replica test (test_runner) pass, then saas-poc's `.pg` suite against a v19 compute (real Postgres, one run at a time).
   Read pass/fail totals; Peat's own known 19 issues (VM/FSM page asks, FORK.md) must not break a test of ours.

Then: add the v19 EXTENSIONS=hb layer (pgvector, pg_search with `--features pg19,unsafe-postgres`, plpgsql_check, pgroll untouched),
build the image by hand, rebuild each company fresh on it.
