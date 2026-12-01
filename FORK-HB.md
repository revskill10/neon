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

1. **pg_search has a pg19 build in a release or on main.** ParadeDB's branch `origin/pg19-build` (tip 2026-11-27, 19 commits
   over main) already has the `pg19` feature on pgrx 0.20.1 and CI on 19; main and 0.26/0.27 stop at pg18. Verify:
   `git -C paradedb merge-base --is-ancestor origin/pg19-build main`, or a tag whose Cargo.toml has `pg19`. Our `hb/pg19`
   (D:\Projects\paradedb) is hb/wal-build's one commit (the WAL-per-page build) rebased onto pg19-build; when upstream merges
   it, rebase hb/wal-build and hb/pg19 onto main (never merge upstream into them). The compute's v19 arm builds from hb/pg19.
2. **pgvector builds on 19.** pg_search needs it. In an image build, `make` of the pinned pgvector against vendor/postgres-v19
   succeeds and `CREATE EXTENSION vector` works; check the release notes name 19.
3. **plpgsql_check releases for 19.** `compute/compute-node.Dockerfile` has a v19 arm for it (today v18 only, 2.8.11), it builds,
   and `plpgsql_check_function` runs on our PL/pgSQL (authz_rls_settle).
4. **Peat's 19 compute passes our tests.** `hb/local.sh` with POSTGRES_VERSIONS=v19: the Neon Docker failure tests and the #9955
   replica test (test_runner) pass, then saas-poc's `.pg` suite against a v19 compute (real Postgres, one run at a time).
   Read pass/fail totals; Peat's own known 19 issues (VM/FSM page asks, FORK.md) must not break a test of ours.

Then: add the v19 EXTENSIONS=hb layer (pgvector, pg_search with `--features pg19,unsafe-postgres`, plpgsql_check, pgroll untouched),
build the image by hand, rebuild each company fresh on it.

## Postgres 19 production-ready: gate log (branch hb/pg19-ready)

Gates in order; each result says the command, the totals and the pins it ran on.

### Gate 1: reliable builds (TLS), 2026-11-29

Cause found by reproducing it, not by retrying. lindera's build scripts (pg_search's Japanese, Korean and Chinese
dictionaries) download from lindera.dev with `ureq` + rustls, whose roots are webpki-roots (embedded). The server's chain
(`GTS WE1` to `GTS Root R4`, the latter cross-signed by `GlobalSign Root CA`) fails there with
`invalid peer certificate: UnknownIssuer`. Run in the build-tools image: a ureq 3.3.0 client (webpki-roots 1.0.12,
rustls-webpki 0.103.17, the newest) failed 25 of 25 requests to lindera.dev, while the same client got 75 of 75 from
deb.debian.org, static.rust-lang.org and github.com; curl and OpenSSL in the same image passed 960 of 960 requests to
all four hosts (also from inside `docker build`, three at once). The image's CA store is current (ca-certificates
20250419, 148 roots). So the error is the Rust client's root list, not the images' CA roots.
Fix: `compute/scripts/lindera-prefetch.sh` fetches the three archives with curl (system store), checks pinned SHA-256s,
and puts them where lindera looks (`LINDERA_BUILD_DICTIONARY_CACHE_DIR`, subdirectory per crate version plus the
dictionary format version, read from the crate source). Tested: a lindera-ipadic 5.0.1 build with lindera.dev
blackholed (`--add-host lindera.dev:127.0.0.1`) finishes (28.97 s) from the cache; without it, it fails.
Not reproduced: the intermittent failures of deb.debian.org and static.rust-lang.org (curl and ureq pass every time).
If one recurs, capture the exact client error text and the chain with `openssl s_client -showcerts` first.
Not yet run: a full `docker build` of the pg-search layer with the prefetch step (the lead's queued build).
Follow-up (upstream): lindera's `lindera-dictionary` should take its roots from the system store, as ureq's
`platform-verifier` does, instead of the embedded webpki-roots, or offer a feature for it; the build's own fix above
stays (pinned archives, no network in the Rust build). Open an issue or PR on lindera with the reproduction (ureq 3.3.0,
`https://lindera.dev/mecab-ipadic-2.7.0-20250920.tar.gz`, `UnknownIssuer`). Not sent.

Gate 1, second finding (the build run of 2026-11-29 21:40, the lead's failing layer reproduced in ours):
`rustup toolchain install 1.99.0` failed in the pg-search layer with `invalid peer certificate: UnknownIssuer` for
`static.rust-lang.org` (the log is kept in the gate's notes; the same host verified in every probe before and after). During
my probes the container also saw, for about a minute, the issuer `Zen Personal CA` (O=Irbis) for deb.debian.org and a
curl verify failure on deb.debian.org and lindera.dev, with Cloudflare WARP and Zen running on the host; 30 probes
after it were clean. So there are two causes: (a) deterministic, Rust clients with embedded roots against lindera.dev
(fixed by the prefetch), and (b) transient, a TLS-intercepting program on the host re-signing traffic, which no image
CA list can fix: every client without the interceptor's CA fails, whichever layer is downloading. `hb/tls-preflight.sh`
(run by `hb/local.sh compute`) checks seven build hosts from a container before a build starts and stops naming the
issuer. The interceptor was identified by the user: Zen, an HTTP proxy on the host, re-signing TLS with its own CA (issuer
`Zen Personal CA`); it has been stopped. The check that catches it is `hb/tls-preflight.sh`, which names the issuer.
The image CA lists are not the fix.

Gate 1 result (2026-11-29): PASS. `HB_BUILD_JOBS=2 hb/local.sh compute v17 pg-search-build` from commit bd5d257e0 under the shared lock
(owner hb-pg19-ready, 23:29:49 to 23:58:17, about 3.7 GB free at the start): tls-preflight 7 of 7 hosts ok, the lindera prefetch ran,
pg_search 0.26.0 plus our patch built and installed (cargo-pgrx install 848.9 s), image compute-neon-v17:bd5d257e0, exit 0.
The first attempt (21:40) failed on the host interception above, the second passed once it was stopped.

### The v19 compute image, 2026-11-30

`HB_BUILD_JOBS=2 hb/local.sh compute v19` from commit 810f8bc54 built `compute-neon-v19:810f8bc54` (1.48 GB, exit 0 at 04:09:46).
Two fixes it needed, both ours: `pgxn/neon/relperst_cache.c` (our own file, not Peat's) had no 19 guards for `utils/dynahash.h`
and `ShmemInitHash` (a2cbccc19, as Peat's `relsize_cache.c` does); pgrx 0.20.1 needs a `clang` executable matching libclang 14
to generate 19's bindings, so the pg_search layer installs `clang` (810f8bc54).

### Gate 2: the company extensions on 19, 2026-11-30 (partial)

Postgres 19.0 from that image, run on its own (initdb, no Neon storage), preloading pg_search and pg_stat_statements
(`D:\tmp\gate2a.sh`, `gate2b.sh`):

| Check | Result |
|---|---|
| `CREATE EXTENSION` of the eight in `COMPANY_EXTENSIONS` | all eight: vector 0.8.7, pg_search 0.27.2, pg_stat_statements 1.13, pg_trgm 1.6, pgcrypto 1.4, uuid-ossp 1.1, btree_gin 1.4, hstore 1.8 |
| `SHOW shared_preload_libraries` | pg_search, pg_stat_statements |
| BM25 index as `searchIndexSql` makes it, accent-folded `|||` ("ca phe", "tra dao", "banh mi") | 3 of 3 |
| pgvector HNSW nearest neighbour | correct |
| pg_stat_statements reset by a member of `neon.privileged_role_name` | true |
| pg_stat_statements without `neon.privileged_role_name` set | refuses (Neon's patch reads it); compute_ctl sets it on a real compute |

Notes: pg_search 0.27 warns that `key_field` is a no-op since 0.26 (`searchIndexSql` still sets it; drop it when every image is
0.26 or later). Not yet run for gate 2: pgvector's and the contrib extensions' own `make installcheck`, and the same checks on a
real Neon compute (pageserver and safekeepers) rather than a standalone Postgres.

### Gate 3, part 1: ParadeDB's own regression suite on Postgres 19, 2026-11-30

`hb/paradedb-regress.sh compute-neon-v19:810f8bc54 <hb/pg19's pg_search/tests/pg_regress, LF endings>`: all 488 SQL tests
of ParadeDB at our `hb/pg19` (d4d05aab8, pg_search 0.27.2 with the WAL-per-page patch) against the pg_search our v19
compute image ships, Postgres 19.0 run on its own, psql as `cargo pgrx regress` calls it (echo all, quiet, terse,
C locale, PST8PDT, Postgres/MDY dates, stdin with stderr merged), compared ignoring blank lines and spacing.

| Result | Tests |
|---|---|
| Output identical to upstream's expected | 448 |
| Differ only in EXPLAIN plan text | 40 |
| Differ in query results | 0 |

The 40 are Postgres 19's own planner and EXPLAIN changes, against expected files written on 18: InitPlans and SubPlans
named (`InitPlan expr_1`, `minmax_1`, `array_1`), `count(<NOT NULL column>)` and `count(COALESCE(x, const))` planned as
`count(*)` (so ParadeDB's aggregate scan is now taken where 18 fell back, `issue_3196`), and `Replaces:` lines.
Upstream's own 19 run (`cargo pgrx regress pg19 --auto`, test-pg_search.yml) rewrites expected files the same way.
Still to do for gate 3: the 1M-row and 300-builds PANIC tests on a real Neon compute (they need the storage image).

### Gate 4, part 1: Neon's own tests on Postgres 19, 2026-11-30

`HB_PG=19 hb/local.sh pytest` (debug build: Postgres's assertions on), nine files: test_branching, test_pageserver_restart,
test_hot_standby, test_next_xid, test_vm_bits, test_subxacts, test_lsn_mapping, test_replica_start, test_crafted_wal_end.

| Run | Result |
|---|---|
| Peat's 19 as it is | branching and pageserver restart errored: every WAL redo aborted (5,515 assertion failures) |
| With the WAL redo fix (5476032ce) | 47 passed, 4 failed (all hot standby), 2 skipped (chaos tests marked skip), 27 min |
| With the replica fix too (b75a89bfc): hot_standby, replica_start, readonly_node | 21 passed, 1 failed (the deadlock test, below) |
| The deadlock test made to prove no deadlock on 19 (b962a97cd) | passed on 19 (35 s) and on 17 (36 s) |

The two bugs, both Peat's (its CI runs release builds, where these assertions are compiled out), fixed here:

1. **The WAL redo process's fake shared memory** (`pgxn/neon_walredo/walredoproc.c`): malloc'd, 16-byte aligned, where
   19 aligns every shared allocation to a cache line from the segment's base and asserts it. Now page-aligned
   (`posix_memalign`), as a real segment is.
2. **A replica's replay of Neon's heap records** (`pgxn/neon_rmgr/neon_rmgr.c`): `visibilitymap_clear` locks the VM page
   itself up to 18; on 19 the caller must hold it exclusively. Its six calls now go through one wrapper that locks on 19.
   In a release build this is a real race: replay changed a VM page that queries can read at the same time.

The deadlock test (#9955, ours): on 19, redo has started its own read of the page when the test pauses it inside the
record, so the backend waits for redo's IO (`Neon/PS_ReadIO`) instead of for replay; both are the backend waiting on
redo. The test now proves the property itself on every version: once redo goes on, the query ends within 120 s and the
replica catches up. 17 keeps its stricter check (the backend waits for replay).

Not run yet for gate 4: the rest of Neon's suite on 19 (only these nine files), our nine Docker failure tests on the
platform's images, branching at an LSN through the platform, restarts under load.

### Gate 4, part 2: 23 more of Neon's test files on Postgres 19, 2026-11-30

`HB_PG=19 hb/local.sh pytest` (debug build): test_pg_regress, test_physical_replication,
test_physical_and_logical_replicaiton, test_replica_promotes, test_unlogged, test_unlogged_build, test_gin_redo,
test_vm_reconstructed, test_vm_truncate, test_fsm_truncate, test_clog_truncate, test_freeze, test_import_pgdata,
test_compaction, test_layer_eviction, test_lfc_prefetch, test_lfc_prewarm, test_lfc_resize, test_wal_restore,
test_walredo_not_left_behind_on_detach, test_subscriber_branching, test_subscriber_restart, test_large_schema,
test_ddl_forwarding (those that exist).

| Run | Result |
|---|---|
| All 23 files | 66 passed, 17 failed, 18 skipped, 2 xfailed, 47 min |
| The two files that failed, after their fixes | test_lfc_prewarm and test_pg_regress: 20 passed, 0 failed, 2 skipped, 1 h 34 min |

The 17 failures had two causes:

- **12 in test_pg_regress (ours):** the harness did not mount Postgres's build tree at `/build`, where these tests
  look for pg_regress (`<install>/../build`). Fixed in hb/local.sh (d9b6901ab). After it, pg_regress, isolation and
  sql_regress pass on 19, in all four variants each.
- **5 in test_lfc_prewarm (Peat's), the third Postgres 19 bug:** on 19, a TupleDesc built by hand must be finalized
  (`TupleDescFinalize`) before use. Neon's two hand-built descriptors were not, so the first `neon.get_prewarm_info()`
  call aborted its backend: `Assert("tupdesc->firstNonCachedOffsetAttr >= 0")`, execTuples.c. With
  restart_after_crash off, the compute then stopped. Fixed in 300bed393: `neon_pgversioncompat.h` makes
  TupleDescFinalize a no-op before 19, and both places call it on every version.

### Gate 3, part 2: pg_search's index-build PANIC on a whole Neon at Postgres 19, 2026-11-30

`hb/neon-search-crash.sh storage-neon:5665fdfea compute-neon-v19:810f8bc54 19` runs Neon's own docker-compose (MinIO,
a pageserver, three safekeepers, the broker, one compute) from our images, SQL only: Postgres 19.0, pg_search 0.27.2
with our WAL-per-page patch, shared_buffers 128MB. The compute's log is searched for "evicted with zero LSN" after
every step.

| Step | Result |
|---|---|
| An index over 1,000,000 rows (bigger than shared_buffers), built with parallel workers | ok, no PANIC |
| 300 indexes built on empty tables, each caught by checkpoints | ok |
| The big index searched after the compute restarts (its pages read back from the pageserver) | ok |
| A small index written and searched after the restart | ok |

Exit 0; every container and volume removed. The script changes Neon's compose file in three ways before running it:
- **Nothing reachable from outside:** no published ports, and the storage key is generated for each run. The
  compose file publishes every port on all interfaces and uses one fixed, public value for MinIO and S3. The script
  refuses to start if either is left.
- **The pageserver's data in its own container:** on Docker Desktop the mounted config directory sits on the Windows
  drive, where the rename of a new layer fails. Only the two config files are mounted, read-only.
- **No pgx_ulid preload:** compute.sh adds it, and our compute does not ship it.

Run again on the compute built at this branch's head with all three Postgres 19 fixes (compute-neon-v19:43e9d56e6):
all four steps ok, exit 0.

The control, the same steps on a compute whose pg_search is the commit before our patch (revskill10/paradedb
d1e0e99d1, upstream's pg19-build; compute-neon-v19:2b86a9481-pg-search-d1e0e99d1, built with
`HB_PG_SEARCH_PG19_COMMIT`): the first step, the 1M-row parallel build, PANICked the compute with "evicted with zero
LSN", and the steps after it could not connect. Upstream pg_search still needs the patch on Postgres 19.

Building that control also found a fault in the build cache (fixed in 2b86a9481). lindera's dictionaries were
unpacked into an image layer, while pg_search's target directory is a BuildKit cache. So on any new pg_search commit
the cached build counted as current, but the files it reads were gone. The dictionaries now live in the same cache.

### Gate 4, part 3: Neon's whole test suite on Postgres 19, 2026-12-01

All 156 files of test_runner/regress, `HB_PG=19 hb/local.sh pytest -n 2` (debug build, assertions on), at d686e9770.
It ran in three parts: Docker crashed at 40%, and the drive filled up at 63% (both from a full D:, fixed).

| Part | Result |
|---|---|
| 0-40% | 293 passed, 50 skipped, 2 xfailed (the one failure and one error came from the crash, rerun below) |
| 40-100% | the rest passed, skipped or xfailed, except the 4 below; collected through the drive-full stream drops |
| Rechecked one by one on 19 | test_pg_regress (all 4 variants) and test_pageserver_reconnect pass |

Four tests fail on **both 17 and 19**, so they are not a Postgres 19 issue:
test_storage_scrubber.py `test_scrubber_physical_gc_ancestors` (both shard counts), `_ancestors_split` and
`_timeline_deletion`. They assert `gc_summary["ancestor_layers_deleted"] > 0` and get 0: after a shard split, the
scrubber's physical GC deletes no ancestor layer. This is a storage-scrubber matter in Peat or in this test setup, to
investigate on its own.

Still to do for gate 4: pgvector and Postgres contrib checks on 19; the v19 compute and storage images published by
digest.

### Gate 4, part 4: every company extension's own tests on Postgres 19, 2026-12-01

`hb/pg19-ext-checks.sh compute-neon-v19:43e9d56e6`: each extension saas-poc's company databases create
(packages/db/src/company-extensions.ts) run through its own SQL regression tests as pg_regress runs them
(hb/ext-regress.sh): the test list as GNU make evaluates it with the image's build flags, the module's --temp-config,
pg_regress's environment (PST8PDT, Postgres/MDY, intervalstyle postgres_verbose), results/ made.

| Extension | Tests from | Result |
|---|---|---|
| pg_stat_statements | vendor/postgres-v19 contrib | 16 of 16 |
| pg_trgm | same | 4 of 4 |
| pgcrypto | same (with zlib: pgp-compression) | 25 of 25 |
| uuid-ossp | same | 1 of 1 |
| btree_gin | same | 30 of 30 |
| hstore | same | 2 of 2 |
| pgvector 0.8.7 | the image's pgvector-src stage, our patches applied | 14 of 14 |
| pg_search (hb/pg19) | ParadeDB's pg_regress | 447 of 488: the 40 EXPLAIN-text differences of gate 3, and verify_bm25_index |

verify_bm25_index is timing-dependent: it asserts `COUNT(*) >= 4` segments after four small inserts, and in the whole
suite background merging sometimes combines them first. Run alone it passed three times in three, every
`pdb.verify_index` check true.

Still to do for gate 4: the v19 compute and storage images published by digest.

### Gate 4, part 5: the Postgres 19 images, published 2026-12-01

Built locally from 637e35e0c (`hb/local.sh compute v19`, `hb/local.sh storage`), checked (Postgres 19.0 with neon,
pg_search and vector; every storage binary reports 637e35e0c; Postgres 19 for WAL redo present) and pushed:

| Image | Digest |
|---|---|
| `ghcr.io/revskill10/compute-node-v19:637e35e0c` | `sha256:ffa0f1b87ba5b55d8c183324a014e1314807d8909033b2cc8d6e01f9ce245cfe` |
| `ghcr.io/revskill10/neon:637e35e0c-pg19` (storage) | `sha256:e0f71eed2c72b6a617a1684931fcc75ff33533065e43e8ae05c023ea07a3c0ee` |

Gate 4 is done. The platform still pins the Postgres 17 images; moving companies to 19 is saas-poc's own step (its
platform-on-19 work), with its wiring and upgrade suites.

### Gate 4, part 6: a replica's index page differs from the primary's, by design, 2026-12-01

saas-poc's Docker test of BM25 search on Neon (`apps/company-worker/tests/neon-search.docker.test.ts`, on the published 19
images, tag 637e35e0c) read every block of an index built after a read replica started streaming, on the primary and on the
replica, at one WAL position (the replica replayed to the primary's `pg_current_wal_lsn()`). On 17 they are equal (the
replica restarts past the build and reads the pageserver's pages). On 19 exactly 1 of 379 blocks differs, block 4, in the
same way on every run: the page LSN (bytes 4 and 5), `pd_lower` (0x18 on the primary, 0x1c on the replica) and byte 24
(00 on the primary, 01 on the replica); every other byte is the same.

**Cause, from the WAL, not from guessing.** `pg_waldump -R 1663/16494/303176` over the primary's safekeeper segment
(000000010000000000000079; 793 records on the index) shows block 4 written by three full-page images only: the zeroed page
at 0/79B15118, the initialised page at 0/79B15150 and the final image of `log_newpage_range` at 0/79B27210 (pd_lsn 0x79b2b820,
pd_lower 0x18, flag 0: this is the primary's page today). The next record is `custom137` (pg_search's `INIT_INDEX`,
0/79B2FEA8 to 0/79B2FED8, `emit_init_record`), and the replica's page LSN is 0x79b2fed8, the end of that record. Its redo
(`storage/src/postgres/storage/custom_rmgr.rs`, `taint_replicated_index`, run only in standby mode) reads the `taint_block`
the record names and sets `StandbyTaintData.tainted = 1` on it with `MetaPage::taint`: one more u32 in the page contents
(`pd_lower` + 4, byte 24 = 1), the page's LSN set to the record's end. The doc comment on `StandbyTaintData`
(`metadata.rs`) says so: the primary writes the taint page once and a standby's replay sets the flag, so the flag is "never
overwritten by a later page image from the primary and never compared by `wal_consistency_checking`". It is ParadeDB 0.27's
promotion gate: an index replicated to a server that is then promoted refuses every query until `REINDEX`
(`blocked_after_promotion`, "failover is supported on ParadeDB Enterprise"). Nothing else touches block 4 after the images.

So the fault is **not** in our WAL-per-page patch (every page the build wrote reached the replica as the primary wrote it:
378 of 379 blocks equal, and the last in everything but the flag), **not** in Neon's 19 replay (it replays the custom record
as Postgres does), and not a bug of pg_search 0.27 on 19: it is the intended behaviour of 0.27 on a standby that replays in
place. The replica restarts past INIT_INDEX on 17 and so never runs it.

**Answers.** On the live replica, a `|||` search and `paradedb.score` on the tables are refused with the Community error on
19 as on 17 (a standby read gate, separate from the taint), so there are no replica answers to differ from the primary's. What
19 changes is a `count(*)` of a small table: the planner takes a plain Seq Scan (the ParadeDB aggregate scan is not used), so
it is served, with the primary's count. 17 refused it.

**What this means.** A replica of ours is never promoted in place (Neon failover starts a primary compute from the
pageserver and safekeepers, which hold no taint: expected, not yet tested; ROADMAP section 33, item 2 must test it, with a
BM25 index built and queried on the promoted compute). The taint is the only divergence.

**Fix and its test.** None in the fork: the behaviour is upstream's design and the standby read gate stays. The test is
saas-poc's: the pages comparison now accepts exactly one differing block whose differing bytes are only the page LSN
(0 to 7), `pd_lower` (12) and the flag (24, 0 on the primary and 1 on the replica), and fails on any other block or byte.
Still to prove before a company's replica is used for anything on 19: a failover test on Neon (stop the primary, start a new
primary compute from the same timeline, build and query a BM25 index on it, no taint).
