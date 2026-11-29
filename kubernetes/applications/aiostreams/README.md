# AIOStreams storage recovery

The AIOStreams data claim is prebound to the restored Longhorn volume declared
in `app/restored-storage.yaml`. Both objects are excluded from Flux pruning and
the PV uses `Retain`; storage removal therefore requires an explicit recovery
and ownership decision. The chart references the existing claim instead of
provisioning a PVC.

The original Helm-created PVC is separate from the restored claim. Its Helm
release manifest has `helm.sh/resource-policy: keep`; the original PV must also
be set to `Retain` and its existing binding verified before applying the claim
change. Neither an available backup nor a successful chart render alone proves
application or SQLite recovery. Verify the replacement volume's health and a
completed backup after cutover. Detailed incident evidence belongs in the
private operations record.
