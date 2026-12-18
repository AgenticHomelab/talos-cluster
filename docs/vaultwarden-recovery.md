# Vaultwarden recovery and upgrade gates

Vaultwarden application recovery requires a consistent backup of its persistent SQLite/application data, compatible schema and a tested restore. Longhorn replica health and snapshot listings are not a validated application restore.

The exact runbook, machine/security identifiers, operator evidence and
recovery prerequisites are retained in the
[private owner document](https://github.com/AgenticHomelab/homelab-secrets/blob/main/docs/vaultwarden-recovery.md).

All production operations still require their separately approved changes,
current source review and verified live acceptance.

## Isolated Longhorn SQLite check

After operational approval and cluster health review, run
`python3 scripts/verify_vaultwarden_restore.py --execute` from the operator
workstation with the `omni-talos-home` context. This selects the newest completed
snapshot by Longhorn metadata, creates a random scratch namespace with deny-all
network policy and a temporary CSI StorageClass, then provisions a one-replica
copy. The class temporarily exposes the credential-free backup locator to
StorageClass readers. The script validates the new binding before mounting it
read-only in a disposable pod. It checks SQLite integrity and table names in
bounded memory, including any WAL. It never starts Vaultwarden.

The script waits for namespace deletion and CSI reclamation. After interruption
inspect the printed scratch name, claim UID and volume handle. Remove only
verified scratch resources. Never delete a production binding or force finalizers.
Compare the Longhorn inventory with the baseline and run `scripts/ha-audit.sh`.
This check establishes neither a quiesced application backup nor functional
recovery. Retain dated results in the private runbook.
