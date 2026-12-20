# Argon workflow benchmarks

This suite measures an explicit Argon engine checkout. It distinguishes a metadata-only fork from a sandbox with a physical MongoDB copy and capture ready, then measures the first native query, captured-write visibility and storage after divergence. Every successful run writes all timing samples, nearest-rank p50/p95/p99, configuration, environment and source provenance.

The current runner targets Argon **v2.1.2+** and its `/v2` Go module. `scripts/run.py` uses a temporary module replacement, freezes the explicitly selected engine source, and records its Git ref, matching release tag when present, dirty status, tracked diff SHA256, complete source manifest/hash and build module information. It also archives the frozen engine and executable suite source, including untracked files; unpublished code is labelled accordingly. The suite's executable source hash identifies runner changes before a suite commit exists. Reproduce pre-v2.1.2 reports with their recorded historical suite commit; their imports and import contract differ from the current runner.

## Run locally

Requires Go 1.26.11 or Go 1.27.4+, Python 3.12+, Git and MongoDB 7+ configured as a replica set. The examples and CI use Argon v2.13.3, Go 1.26.12 and MongoDB 7.0.50. Earlier Go 1.27 releases also need the `crypto/x509` security update. Use an isolated database deployment. The suite creates unique `argonbench_meta_*` and `argonbench_src_*` databases plus physical sandbox databases, and removes its databases after each scenario. It never uses the normal `argon_wal` metadata database. Abrupt process termination can leave these fixture databases behind.

```sh
export MONGODB_URI='mongodb://localhost:27017/?replicaSet=rs0'
export GOCACHE=/tmp/argon-benchmark-go-cache
export GOTOOLCHAIN=go1.26.12
python3 scripts/run.py --engine /absolute/path/to/argon --ref v2.13.3 -- \
  -sizes 1000,10000 -concurrency 1,4 -depths 1,4 \
  -metadata-samples 100 -workflow-samples 20 -read-samples 20
```

Each run gets a fresh `results/<UTC timestamp>/` directory. Set `--results /new/output/directory` before `--` to choose it. Existing result directories are rejected. Add `--ref <exact-engine-commit>` before `--` to measure that committed tree even if the source checkout later changes. Both engine and suite source are frozen before building; later edits in the original checkouts cannot affect the measured binary. The wrapper rejects edits detected during the copy.

To run both the suite and MongoDB in containers (an explicitly selected engine is still required):

```sh
export ARGON_ENGINE_SOURCE=/absolute/path/to/argon
mkdir -p results
docker compose up --build --abort-on-container-exit --exit-code-from bench
# Removes only this Compose project's test deployment and volumes.
docker compose down -v
```

The Compose configuration and the `scripts/*_docker.sh` recipes pin MongoDB 7.0.50 by image digest and configure replica set `rs0`. Reports recorded before 2026-12-02 ran MongoDB 7.0.45 and the 2026-12-02 merge undo walkthrough ran 7.0.48, as each states; rerunning their script now starts 7.0.50, so a rerun is a new measurement, not a repeat of the recorded one. Host-local and container measurements are separate environments and must not be compared as equivalent runs. CI exercises the container recipe; recorded local reports state their own MongoDB version and environment. Fixture writes finish before import and the runner explicitly acknowledges the engine's quiesced-source requirement.

## Measurements and definitions

| Metric | Boundary |
|---|---|
| `metadata_fork_ms` | `CreateBranch` against inherited history, no physical checkout |
| `sandbox_capture_ready_ms` | Fork + full checkout + capture startup readiness acknowledgement |
| `first_native_query_ms` | New Mongo client/handshake + verified indexed `FindOne`, after readiness |
| `native_write_ack_ms` | One native `$inc` with majority write concern |
| `capture_ack_to_observed_ms` | Native acknowledgement → polling observes the committed WAL event; includes polling/query overhead |
| `native_write_to_observed_ms` | Native update start → that same visibility observation |
| `head_materialize_as_shipped_ms` | Full inherited collection read, before this suite creates an explicit snapshot |
| `head_materialize_after_snapshot_ms` | Same read after an explicit snapshot at imported main |
| `historical_25pct_ms`, `historical_50pct_ms` | Full collection replay at 25%/50% of seeded document count as a target LSN; control records also consume LSNs |
| `divergence_bulk_and_capture_ms` | Repeated native bulk updates + capture barrier, one sample per concurrent branch |

The imported data has deterministic string IDs and a 128-byte payload. `-depths` counts ancestry edges from imported main to the workload parent; it is distinct from historical replay LSN. Sandbox workflows and divergence run after the imported-main snapshot phase, so their inherited source has an explicit snapshot. Every first query must return the known document; captured point materialization must contain the new value. Divergence must capture exactly `workers × min(documents, divergence-docs) × divergence-rounds` WAL records; any mismatch fails the run.

Metadata storage observations use MongoDB `dbStats` and keep logical data, allocated collection bytes and allocated index bytes separate. Each checked-out database is measured too: a sandbox consumes a full physical copy in this architecture. Divergence records raw stored WAL BSON bytes and changed current-document BSON bytes, followed by explicit divergent snapshots. That ratio counts repeated updates in the numerator and each changed current document once in the denominator; it excludes snapshots, indexes and physical copies. It is not disk amplification. WiredTiger allocation deltas are quantized, can include retained freed pages and are not universal per-branch prices. Storage measurements currently require the MongoDB chunk backend.

All samples are retained, including first executions. There is no discarded warmup or coordinated-omission correction. A fixed worker count submits the next operation after the previous finishes (closed loop); scenarios and phases run sequentially. Concurrency is within a phase, not an externally sustained arrival rate. Small local sample counts describe that run; p99 with fewer than 100 samples is generally the maximum and does not establish production tail latency. Absolute rates depend on journal, write concern, CPU, RAM, storage and topology.

## Expanded scale/concurrency matrix

```sh
export ARGON_ENGINE_SOURCE=/absolute/path/to/argon
./scripts/expanded.sh
```

This runs 1k/50k/1m documents × 1/4/16 workers × 1/4/16 ancestry depth, with 1,000 fork, 200 workflow and 100 read samples per phase, 1,000 changed documents and 10 divergence rounds. It is resource intensive and has a 24-hour deadline. It is a runnable experiment plan, **not a claim that this matrix has been measured**. Override flags at the end to scope a run. For a quick smoke test use one size, one worker and two samples.

## Pull-request CI

The PR and main-branch workflow checks out companion engine release `v2.13.3` beside the suite, resolves its exact commit, builds the Go 1.26.12 Docker recipe, and starts the Compose MongoDB replica set. It runs the runner's Go unit tests followed by one 100-document / one-worker / one-level smoke cell, with two workflow samples and six required captured divergence updates. `--ref` is the resolved commit; CI verifies the engine/suite refs and actual Go version in the generated provenance. The job attempts to retain raw samples, reports, source archives and logs for 14 days. Optional artifact uploads can fail when account storage is full; test and provenance failures still fail CI. Published measurement bundles remain in this repository.

This job checks correctness and reproducibility of the container workflow. Its tiny sample counts and shared CI runner are unsuitable for performance SLAs or comparisons with the recorded local matrix. The historical reports and their measured suite refs remain unchanged.

## Published results

The [report index](reports/README.md) lists every recorded run, newest first, and says which are benchmarks and which are transcripts. [RESULTS.md](RESULTS.md) summarises the headline numbers. Historical numbers retain their original date and exact scope. New results include raw samples and source hashes; no dirty working tree is identified as a released engine version. Benchmark failure exits nonzero and does not publish a complete report.

## CLI workflow as the database grows

`scripts/cli_scale.py` times the published CLI itself, one whole command at a
time, as a user waits for it in a terminal. For each document count it seeds a
source database, imports it, checks out `main`, then repeats a branch workflow:
create a branch, check it out, read from it, update documents through the driver
while `argon watch` captures them, diff, preview a merge and apply it. It also
times `argon sandbox create` to a first read and point reads by `_id`.

```sh
scripts/cli_scale_docker.sh 2.4.0 results/cli-scale --sizes 10000,100000,1000000
```

The wrapper needs Docker and Python 3 on the host. It installs that `argonctl` version from npm
into a container that shares the MongoDB container's network namespace, checks
the binary against the package's own checksum, publishes no ports, and removes
both containers when it finishes. `WIREDTIGER_CACHE_GB` (default 2) sets
mongod's cache. To use your own replica set and binary instead, run
`scripts/cli_scale.py --binary /path/to/argon --version 2.4.0 --output /new/dir`
with `MONGODB_URI` set; it needs Python 3.11+, `pymongo`, and Linux for the
memory samples.

| Metric | Boundary |
|---|---|
| `seed_native_insert_ms` | Driver `insert_many` of every document into the source database, 1,000 per batch, majority acknowledgment |
| `import_ms` | `argon import database` of that source |
| `new_branch_to_first_read_ms` | `argon branches create` + `argon checkout` + a new client's first `find_one`; the three parts are also recorded separately |
| `sandbox_create_to_first_read_ms` | `argon sandbox create` + a new client's first `find_one` |
| `point_read_by_id_us` | `find_one` by `_id` on a checked-out branch over a warm connection, microseconds |
| `bulk_update_<n>_ms` | One unordered `bulk_write` of `n` single-document `$inc` updates on the branch, majority acknowledgment, with `argon watch` running |
| `capture_after_ack_<n>_ms` | That acknowledgment → all `n` updates present in Argon's history; includes 20 ms polling |
| `diff_<n>_changed_ms` | `argon diff` with `n` documents changed and capture complete |
| `merge_preview_<n>_changed_ms`, `merge_apply_<n>_changed_ms` | `argon merge preview`, then `argon merge apply` of that plan into a checked-out `main` |

Every timing is wall clock around the whole process, so it includes process
start-up and connecting. The wrapper runs the binary the npm launcher starts,
not the launcher, so Node start-up is excluded. Workflows run one at a time
against an otherwise idle database. The run fails unless every diff and merge
plan lists exactly the updated documents, every merge lands in `main`, and
`main` ends with the expected document count and update total. Peak resident
memory per command is sampled from `/proc/<pid>/status` (`VmHWM`) every 20 ms;
a spike in a command's last 20 ms can be missed. Storage rows are `dbStats`
taken right after the writes, before WiredTiger has necessarily flushed them,
so read the logical bytes and treat allocated bytes as a lower bound.

`scripts/interleaved_release_docker.sh <version A> <version B> <output file> <documents> <rounds> [changed]` alternates two npm releases on one project, round by round, so that both see the same background load; `scripts/mongod_log_window.py` sums MongoDB's logged operations inside time windows of such a run.

`scripts/live_source_walkthrough_docker.sh <version> <output directory> [orders]` runs the path from an online import of a database that is being written to a reviewed write-back, on two private MongoDB replica sets, and writes a transcript.

`scripts/sandbox_ready_docker.sh <version> <output directory> [sandbox_ready.py flags]` times what an agent waits for with a published release: `argon sandbox create --watch` until its reply, then a first majority-acknowledged write on the returned connection string. It also times `branches create` and `checkout` separately, starts 1, 4 and 16 sandboxes together, and samples the host's load every 30 seconds into `host-load.log`. `--fixtures`, `--rounds`, `--concurrency` and `--concurrency-fixture` change the matrix.

`scripts/sandbox_safety_walkthrough_docker.sh <version> <output directory>` runs a published release against MongoDB with access control and writes a transcript. The transcript shows the indexes built in a sandbox, a duplicate key refused there, a `--credential` sandbox user refused outside its database and revoked on discard, and a merge that conflicts with a unique index. Passwords are masked.

`scripts/atlas_source_walkthrough_docker.sh <version> <output directory> <file holding the Atlas URI> [orders]` runs the same path with a MongoDB Atlas cluster as the source. The connection string is read from a file and never printed; the transcript masks the cluster's host and replica-set name, and the script fails if the password or the host appears in any output.

`scripts/merge_undo_walkthrough_docker.sh <version> <output directory>` applies a sandbox's merge to a checked-out `main`, lets an application and a second merge write afterwards, and reverts the first merge with `argon undo --merge <plan-id>`. The transcript shows what an undo by LSN range would have taken with it, the document skipped as a conflict, and that repeating the undo changes nothing.

`scripts/gc_case_docker.sh <version> <sizes> <output file>` times `argon diff` before and after `argon gc` has deleted the parent's entries, the case in which 2.5.0 and later read the parent's snapshot.

This script and the Go matrix above measure different boundaries and must not
be compared: the Go runner calls the engine as a library inside one process.

## Sustained capture and process recovery

Use a SHA256-verified release CLI with a disposable replica set. Install
`pymongo` in an isolated Python environment, then run:

```sh
python3 scripts/capture_recovery.py --binary /absolute/path/to/argon \
  --version 2.13.3 --duration-seconds 600 --output /new/recovery-results
```

The script creates unique metadata and sandbox databases, acknowledges native
writes with majority write concern, and repeatedly verifies complete WAL counts
and reconstructed values. Halfway through, it kills only its own API process,
writes while capture is stopped, restarts, and checks catch-up without lost or
duplicate writes. It also checks graceful shutdown after health-check cycles and
removes only its fixture databases. The output records the release binary hash,
MongoDB version, elapsed time, write counts and recovery duration. This tests API
process recovery, not MongoDB failover, storage loss or a production availability
SLA. Run it independently of timing matrices to avoid self-induced contention.
