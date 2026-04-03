#!/usr/bin/env bash
# trust-dev-cert-macos.sh
#
# Fetches the internal CA certificate from the cluster and adds it to
# the macOS login keychain with full trust. Run this once per machine.
# When leaf certs auto-renew, no re-run is needed.
#
# Requirements: kubectl configured + access to the cluster
# Usage: ./scripts/trust-dev-cert-macos.sh

set -euo pipefail

CA_SECRET="internal-ca-tls"
CA_NAMESPACE="cert-manager"
CERT_FILE="/tmp/dev-example_company_name-internal-ca.crt"
KEYCHAIN="/Library/Keychains/System.keychain"

echo "→ Fetching CA cert from cluster ($CA_NAMESPACE/$CA_SECRET)..."
kubectl get secret "$CA_SECRET" -n "$CA_NAMESPACE" \
  -o jsonpath='{.data.tls\.crt}' | base64 -d > "$CERT_FILE"

# Verify we got something
SUBJECT=$(openssl x509 -noout -subject -in "$CERT_FILE" 2>/dev/null || echo "")
if [[ -z "$SUBJECT" ]]; then
  echo "✗ Could not read certificate. Is the cluster accessible and CA ready?"
  exit 1
fi

EXPIRY=$(openssl x509 -noout -enddate -in "$CERT_FILE" | cut -d= -f2)
echo "  Subject : $SUBJECT"
echo "  Expires : $EXPIRY"

echo ""
echo "→ Adding to macOS System keychain (requires sudo)..."
sudo security add-trusted-cert \
  -d \
  -r trustRoot \
  -k "$KEYCHAIN" \
  "$CERT_FILE"

echo ""
echo "✓ Done. Restart Chrome/Safari and visit https://demo-app.dev.example_company_name.com"
echo "  The certificate warning should be gone."
echo ""
echo "  If you still see a warning in Chrome, go to:"
echo "  chrome://restart  (full restart, not just reload)"
