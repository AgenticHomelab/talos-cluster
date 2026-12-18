#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${HELM_CHARTS_DIR:?Prepare chart archives per docs/testing.md}"
: "${HELM_KUBERNETES_VERSION:?Set the offline Kubernetes rendering version}"
python3 -B scripts/tests/ingress_policy.py
