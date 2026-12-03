#!/bin/bash
# One-time: lets GitHub ask Apple to notarize every Vela release, so Vela opens
# with a normal double-click (no right-click ▸ Open, no "Open Anyway").
#
#   bash scripts/setup-notarization.sh
#
# Before running it:
#   1. Run scripts/setup-certificate.sh and pick your "Developer ID
#      Application" certificate. (Apple only notarizes apps signed with that kind.)
#   2. Make an App Store Connect API key: appstoreconnect.apple.com ▸ Users and
#      Access ▸ Integrations ▸ App Store Connect API ▸ Team Keys ▸ +. Name it
#      "Vela notarize", access "Developer". Download the .p8 file (Apple only
#      lets you download it once) and note the Key ID and the Issuer ID shown
#      on that page.
#
# What it does: checks the key works with Apple, then saves it as the GitHub
# secrets NOTARY_KEY_P8, NOTARY_KEY_ID and NOTARY_ISSUER_ID. Nothing is shown
# on screen or sent anywhere except Apple (to check) and GitHub (to store).
set -euo pipefail

REPO="mlovelace112-maker/VelaBrowser"
SECRETS_PAGE="https://github.com/$REPO/settings/secrets/actions"

read -r -p "▸ Drag the downloaded AuthKey_….p8 file here and press Return: " P8
P8="${P8//\\ / }"; P8="${P8%\"}"; P8="${P8#\"}"; P8="${P8%\'}"; P8="${P8#\'}"; P8="${P8% }"
[[ -f "$P8" ]] || { echo "✗ Couldn't find that file."; exit 1; }
DEFAULT_ID=$(basename "$P8" | sed -n 's/^AuthKey_\([A-Z0-9]*\)\.p8$/\1/p')
read -r -p "▸ Key ID${DEFAULT_ID:+ [$DEFAULT_ID]}: " KEY_ID
KEY_ID="${KEY_ID:-$DEFAULT_ID}"
read -r -p "▸ Issuer ID (the long one with dashes): " ISSUER
[[ -n "$KEY_ID" && -n "$ISSUER" ]] || { echo "✗ Both IDs are needed."; exit 1; }

echo "▸ Checking the key with Apple…"
if ! xcrun notarytool history --key "$P8" --key-id "$KEY_ID" --issuer "$ISSUER" >/dev/null 2>&1; then
  echo "✗ Apple didn't accept that key. Check the Key ID and Issuer ID, and that the key has Developer access."
  exit 1
fi
echo "  ✓ Apple accepted it."

echo "▸ Saving the GitHub secrets NOTARY_KEY_P8, NOTARY_KEY_ID and NOTARY_ISSUER_ID…"
if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
  base64 -i "$P8" | gh secret set NOTARY_KEY_P8 --repo "$REPO"
  printf '%s' "$KEY_ID" | gh secret set NOTARY_KEY_ID --repo "$REPO"
  printf '%s' "$ISSUER" | gh secret set NOTARY_ISSUER_ID --repo "$REPO"
  echo "  ✓ Saved with the GitHub command-line tool."
else
  open "$SECRETS_PAGE/new"
  for pair in "NOTARY_KEY_P8:$(base64 -i "$P8")" "NOTARY_KEY_ID:$KEY_ID" "NOTARY_ISSUER_ID:$ISSUER"; do
    printf '%s' "${pair#*:}" | pbcopy
    echo "  Click \"New repository secret\":  Name: ${pair%%:*}   Secret: paste (⌘V) ▸ Add secret"
    read -r -p "  Press Return when that's saved… "
  done
  echo -n "" | pbcopy
  echo "  ✓ Clipboard cleared."
fi

echo
echo "✓ Done. From the next release on, GitHub has Apple notarize Vela."
echo "  Keep the .p8 file somewhere safe (or delete it: you can always make a new key)."
