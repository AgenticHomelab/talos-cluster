# CloudNativePG WAL safety gate

The read-only guard checks Authentik, Matrix and Immich. It originated after
the August 2026 Authentik WAL exhaustion incident. A failure blocks maintenance
and never authorizes repair.

## Incident evidence

The recovered cluster uses three 30 GiB Longhorn PVCs. After recovery, the
primary and one replica carried roughly 600 MiB of `pg_wal`, while
`authentik-postgres-3` still carried roughly 20.2 GiB. That replica also exposed
an inactive `_cnpg_authentik_postgres_2` HA-slot record with roughly 20.15 GiB of
lag even though `authentik-postgres-2` was the current primary.

The effective PostgreSQL setting `max_slot_wal_keep_size` was `-1`, so retained
WAL was not bounded by PostgreSQL. Continuous archiving and scheduled backups
were healthy; archive backlog was not identified as the incident cause.

The post-incident classification was a combination of failover/timeline recovery
pressure and unbounded HA-slot WAL retention while replicas were lagging or
recovering. The 30 GiB expansion provided recovery runway but did not eliminate
the retention mechanism.

## Guard

For an approved read-only check of all three clusters, run

```bash
python3 scripts/automation/authentik_cnpg_safety_guard.py --target all
```

The historical filename and default Authentik result are unchanged. Select
one cluster with `--target authentik`, `--target matrix` or `--target immich`.
Legacy `--namespace` and `--cluster` options are single-cluster alternatives.
The all-target JSON includes one result per cluster under `clusters`. A missing
snapshot or failed collection takes precedence over an unsafe observation.

The live path requires approved access for

- `kubectl get` of each selected CNPG Cluster, its instance Pods and PVCs; and
- unauthenticated read-only HTTP GET requests to each CNPG instance metrics
  endpoint on port `9187`.

Immich restricts ingress. Run only from a permitted network context.
Unreachable metrics block the guard. Do not relax network isolation to obtain a pass.

Supply a single offline snapshot for the selected target, or use `--target all`
with a JSON object mapping each namespace to its own complete snapshot.

```bash
python3 scripts/automation/authentik_cnpg_safety_guard.py \
  --snapshot /path/to/snapshot.json
```

Exit codes are:

- `0`: deterministic evidence is safe enough to continue the maintenance
  preflight;
- `2`: deterministic evidence is present but violates a safety threshold; and
- `1`: evidence could not be collected or parsed safely.

Every non-zero result blocks maintenance eligibility. No caller may interpret
missing evidence as success.

## Temporary safety thresholds

The guard currently blocks when any instance has `pg_wal` at or above **50% of
its PVC capacity**. This is intentionally more conservative than an operational
capacity alert because the current CNPG `volume_size` metrics are `NaN` and the
full PostgreSQL filesystem usage is not available without `exec`.

It also blocks an inactive `_cnpg_` HA slot when its exported retained-WAL/LSN
lag is at or above **10% of that instance PVC capacity**.

The guard additionally blocks when:

- the Cluster is not in `Cluster in healthy state`;
- the `Ready` or `ContinuousArchiving` condition is not true;
- `readyInstances` differs from desired instances;
- any PVC request and capacity are not equal and settled;
- `cnpg_collector_up` is not `1`;
- `archive_status{value="ready"}` is not zero;
- WAL-size or replication-slot metrics needed by the gate are unavailable;
- the primary is missing an active HA slot for a current standby; or
- a standby exposes an HA slot named for the **current primary**, which is a
  stale-role indicator after a switchover/failover.

These thresholds are automation-safety gates, not final alert policy. They are
fixed in code and covered by regression tests so an automation caller cannot
weaken them with command-line flags.

## Maintenance integration

Until a dedicated monitoring/alerting stack is deployed, this guard is a
mandatory preflight before starting another R1 or R2 maintenance lifecycle item.
A failed guard must prevent `DISCOVERED -> VALIDATED -> ELIGIBLE` from reaching
merge eligibility and must not trigger an automatic repair.

The current scheduler/autonomous R1 work remains inactive. This safety gate does
not itself activate a scheduler or grant any merge, Kubernetes, Flux or database
write authority.

## Current storage limits

All three production manifests set `max_slot_wal_keep_size` to 10 GB.
This limits slot retention but cannot prevent archive failures from filling
a volume. See [metrics coverage](talos-metrics.md) and the separate
[isolated database exercise](cnpg-restore-test.md).
