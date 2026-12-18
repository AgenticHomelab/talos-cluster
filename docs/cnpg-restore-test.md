# Isolated CNPG database restore exercise

These templates are excluded from Flux. Apply and cleanup each require explicit
operational approval. Treat restored data and evidence as private. Use a new
protected evidence directory outside Git for every exercise.

| Target | Restore namespace | Database | Representative public tables |
| --- | --- | --- | --- |
| authentik (default) | authentik | authentik | django_migrations, authentik_core_user |
| matrix | matrix | synapse | users, events |
| immich | immich-restore-test | immich | asset, user |

The runner reads the latest completed backup for the selected production
cluster and pins its Barman ID on a one-instance recovery Cluster. Review
capacity and image compatibility first. The external source plugin may read
the archive. Never enable the production WAL writer on a restore.

Immich requires a separately prepared isolated namespace and a read-only
`immich-postgres-restore-source` ObjectStore there, with access to the
production archive and its TLS trust chain. The operator must confirm those
permissions before apply. The runner checks that the object exists and does
not create or remove it. The template retains the extension images and preload.
This database-only exercise does not validate the paired media recovery point.
Use the [Immich recovery procedure](immich.md#isolated-restore-and-production-recovery)
for that separate exercise.

After approval, select the same target and directory throughout. For example,
to request a Matrix restore and later verify it once ready, use

```sh
./scripts/cnpg-restore-test.sh --target matrix --apply --evidence-dir "$evidence_dir"
./scripts/cnpg-restore-test.sh --target matrix --verify --evidence-dir "$evidence_dir"
```

Check the recorded backup ID, recovery duration and result. Verification runs
read-only catalog checks on the restore primary. It does not validate MAS,
bridges, application logins or data completeness. Investigate failed requests
before retrying with a fresh directory. Following separate cleanup approval,
supply the exact test cluster name.

```sh
./scripts/cnpg-restore-test.sh --target matrix --cleanup --approve-cleanup matrix-postgres-restore-test
```

Confirm production health and review leftover storage separately. No PV,
backup, namespace or archive deletion is part of this procedure.
