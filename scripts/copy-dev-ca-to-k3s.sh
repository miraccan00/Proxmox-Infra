#!/usr/bin/env bash
#
# copy-dev-ca-to-k3s.sh
#
# Copies the internal-ca-tls Secret from the main cluster's cert-manager
# namespace to K3s on bly-gitlab-runner-1. This lets K3s issue certs signed
# by the same CA already trusted on your Mac — no new keychain import needed.
#
# Prerequisites:
#   - kubectl configured with access to the MAIN cluster
#   - SSH access to ubuntu@10.90.208.130
#   - jq installed locally
#
# Usage: ./scripts/copy-dev-ca-to-k3s.sh

set -euo pipefail

RUNNER_IP="10.90.208.130"
CA_SECRET="internal-ca-tls"
CA_NAMESPACE="cert-manager"
TEMP_FILE="/tmp/internal-ca-tls-k3s.yaml"

echo "→ Verifying main cluster access..."
kubectl cluster-info --request-timeout=5s > /dev/null

echo "→ Extracting CA secret from main cluster ($CA_NAMESPACE/$CA_SECRET)..."
kubectl get secret "$CA_SECRET" -n "$CA_NAMESPACE" -o json \
  | jq 'del(.metadata.creationTimestamp, .metadata.resourceVersion,
             .metadata.uid, .metadata.annotations, .metadata.ownerReferences,
             .metadata.managedFields)' \
  > "$TEMP_FILE"

SUBJECT=$(kubectl get secret "$CA_SECRET" -n "$CA_NAMESPACE" \
  -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -subject 2>/dev/null || echo "unknown")
echo "  CA subject: $SUBJECT"

echo ""
echo "→ Uploading CA secret to $RUNNER_IP..."
scp -o StrictHostKeyChecking=no "$TEMP_FILE" ubuntu@"$RUNNER_IP":/tmp/internal-ca-tls.yaml
rm "$TEMP_FILE"

echo "→ Replacing K3s CA with main cluster CA..."
ssh -o StrictHostKeyChecking=no ubuntu@"$RUNNER_IP" bash <<'EOF'
set -euo pipefail

echo "  Removing self-signed bootstrap CA certificate..."
kubectl delete certificate internal-ca -n cert-manager --ignore-not-found

echo "  Replacing internal-ca-tls secret..."
kubectl delete secret internal-ca-tls -n cert-manager --ignore-not-found
kubectl apply -f /tmp/internal-ca-tls.yaml

echo "  Triggering re-issue of Traefik dashboard certificate..."
# Deleting the TLS secret causes cert-manager to re-sign it with the new CA
kubectl delete secret traefik-dashboard-tls -n kube-system --ignore-not-found
sleep 5
kubectl wait certificate/traefik-dashboard -n kube-system --for=condition=Ready --timeout=60s

rm /tmp/internal-ca-tls.yaml
echo "✓ K3s now uses the same CA as the main cluster."
EOF

echo ""
echo "✓ Done. Traefik dashboard is now trusted by your Mac:"
echo "  https://$RUNNER_IP/dashboard/"
echo ""
echo "  If you still see a browser warning, do a full Chrome restart:"
echo "  chrome://restart"
