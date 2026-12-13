# jqueue 0.2.0

A standalone durable SQLite job queue for Ject 1.0. It uses [JDB](https://github.com/riffifi/jdb), pinned by commit in the manifest and lockfile. No interpreter changes, database service, or external broker required.

## Install from GitHub

From an existing Ject app:

```sh
ject add jqueue --git https://github.com/riffifi/jqueue --branch main
ject install
ject install --locked
```

The first install records what was resolved in your app's `Ject.lock`; the locked install verifies it. JDB is a native dependency, so review the pinned source and have Rust/Cargo and a native linker available.

## Try it

Have Ject 1.0, Rust/Cargo and a native linker. On Linux, JDB also needs a C compiler and OpenSSL development headers (for example `libssl-dev pkg-config` on Debian/Ubuntu). Review the pinned native dependency before building it. Ject needs a writable cache; use `JECT_HOME` if its usual cache is unavailable.

From this directory:

```sh
ject install --locked
ject test
ject examples/worker.ject jobs.sqlite3 seed 8
ject examples/worker.ject jobs.sqlite3 drain
ject examples/worker.ject jobs.sqlite3 stats
```

The example is intentionally local: `seed` adds JSON jobs, `drain` acknowledges jobs from the default queue, and `stats` prints counts. You can run two drain processes against the same local database file. From a separate Ject app, use `ject add jqueue --path /path/to/jqueue` and `ject install`. Run `sh examples/check-concurrency.sh` (with Python 3 for result checking) to check two simultaneous worker processes.

```ject
import "jqueue" as queue

let conn = queue.open("jobs.sqlite3")
let id = queue.enqueue(conn, {"invoice": 42}, queue="billing", max_attempts=3)
let job = queue.lease(conn, "billing", lease_ms=10000)
if job != nil then
    # Perform idempotent work before acknowledging.
    print job["payload"]
    assert(queue.ack(conn, job), "lost lease; acknowledgement was not recorded")
end
queue.close(conn)
```

## API

| Function | What it does |
| --- | --- |
| `open(path)`, `init(conn)`, `close(conn)` | Open/create a SQLite DB and install the queue schema, initialize an existing **SQLite** JDB connection, or close the connection. |
| `enqueue(conn, payload, queue="default", delay_ms=0, max_attempts=5)` | Insert a persisted JSON value and return its integer job ID. |
| `lease(conn, queue="default", lease_ms=30000)` | Claim one due job or reclaim an expired attempt; returns a job dictionary or `nil`. |
| `ack(conn, job)` | Complete the job while the claim is still live. Returns `false` for an expired, superseded or already-finished attempt. |
| `renew(conn, job, lease_ms=30000)` | Extend a live claim from now without shortening it. Returns the new deadline or `nil` for a stale claim. |
| `retry(conn, job, delay_ms=0, error=nil)` | Return a live job to the queue with a delay, or mark it dead if the attempt budget is exhausted. Returns `"queued"`, `"dead"`, or `nil` for a stale claim. |
| `reap(conn, queue="default")` | Mark expired final attempts dead. Returns the number changed. Leasing also does this sweep. |
| `prune(conn, older_than_ms, queue="default", state="completed", limit=1000)` | Permanently remove up to `limit` terminal jobs older than the requested age, oldest first; returns the number removed. Opt into dead-job retention with `state="dead"`. |
| `get(conn, id)`, `stats(conn, queue="default")` | Read a job or counts by state. The `expired` count is a subset of `leased`; `queued` includes delayed jobs. |

Job dictionaries have `id`, `queue`, `payload`, `state`, `attempt`, `max_attempts`, `available_at_ms`, `lease_until_ms`, `created_at_ms`, `finished_at_ms` and `last_error`. Attempt numbers start at 1 on first claim. Each new claim advances the generation; use the **same database** and the job returned by that claim when acknowledging, renewing, or retrying. The pair `id` and `attempt` fences stale workers; it is not an authorization secret.

### Semantics and limits

- Job state lives in one local SQLite database. Claiming uses an immediate write transaction. JDB gives SQLite a five-second busy timeout. Use a separate connection per worker and a local file; this isn't a networked/distributed queue.
- These are **at-least-once attempt semantics up to the configured retry budget**, not exactly-once execution. A crash or expired lease can cause duplicate work. Make external work idempotent and renew long-running claims before expiry; a stale acknowledgement does not undo work done outside the DB. Do not refresh a job by `get` and reuse that as a lease.
- A claim selects from due jobs by availability time, then ID. Delayed jobs are not claimable until due. A final expired attempt becomes dead on the next queue sweep. Old completed/dead rows are retained unless you explicitly call `prune`; there is no automatic deletion.
- `lease` and `init` manage their own transactions, so use them outside a caller-owned transaction. Queue names are namespacing only, not access control. Use one trusted local app database and don't edit the reserved `_jqueue_jobs` table directly.
- Time is SQLite's local-system UTC wall clock (epoch milliseconds). Large clock adjustments can shift deadlines. Payloads must be valid JSON values; Ject serialization is limited to 262,144 characters. Duration values are whole milliseconds and capped at 90 days. No worker daemon, retries scheduled by the queue itself, or inter-process notifications are provided; call `lease` as part of your worker loop.

### Retain job history for a limited time

For example, after a week, delete at most 1,000 completed jobs from the
default queue in one SQLite statement:

```sh
ject examples/worker.ject jobs.sqlite3 prune 604800000
```

This is permanent. Keep a database backup if you need the history later.
Queued and leased jobs are never deleted by retention, even when a lease
is expired. Dead jobs are retained unless explicitly selected. The age
is measured against SQLite's wall clock; the limit is 1–10,000 rows per
call. The first open after upgrading adds a retention index without
rewriting job rows.
