#!/bin/bash
# Baut die App für TestFlight (nur auf einem Mac mit Xcode, angemeldet im Team Jokesch GmbH).
#   ./testflight.sh              nur bauen, signieren und als .ipa ablegen
#   ./testflight.sh --hochladen  zusätzlich zu App Store Connect hochladen
# Mit Upload-Schlüssel (~/.appstoreconnect/jokesch.env) geht es auch bei gesperrtem Bildschirm.
# Anleitung: docs/testflight.md
set -euo pipefail
cd "$(dirname "$0")"

ziel=export
case "${1:-}" in
  "") ;;
  --hochladen) ziel=upload ;;
  *) echo "Unbekannte Option: $1" >&2; exit 1 ;;
esac

# Apple nimmt jede Build-Nummer nur einmal an, daher Datum und Uhrzeit (UTC)
build=$(date -u +%Y%m%d%H%M)
ordner=build/testflight-$build
mkdir -p "$ordner"

anmeldung=(-allowProvisioningUpdates)
schluessel=$HOME/.appstoreconnect/jokesch.env
if [ -f "$schluessel" ]; then
  # enthält ASC_KEY_ID und ASC_ISSUER_ID
  source "$schluessel"
  datei=$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID:?fehlt in $schluessel}.p8
  [ -r "$datei" ] || { echo "Upload-Schlüssel fehlt: $datei" >&2; exit 1; }
  anmeldung+=(-authenticationKeyPath "$datei" -authenticationKeyID "$ASC_KEY_ID"
    -authenticationKeyIssuerID "${ASC_ISSUER_ID:?fehlt in $schluessel}")
fi

"${XCODEGEN:-xcodegen}"
xcodebuild archive -project JokeschApp.xcodeproj -scheme JokeschApp \
  -destination "generic/platform=iOS" -archivePath "$ordner/Jokesch.xcarchive" \
  -derivedDataPath "$HOME/Developer/_jokesch-build/dd" \
  "${anmeldung[@]}" CURRENT_PROJECT_VERSION="$build"

cp ExportOptions.plist "$ordner/ExportOptions.plist"
plutil -replace destination -string "$ziel" "$ordner/ExportOptions.plist"
xcodebuild -exportArchive -archivePath "$ordner/Jokesch.xcarchive" \
  -exportOptionsPlist "$ordner/ExportOptions.plist" -exportPath "$ordner/paket" \
  "${anmeldung[@]}"

echo "Fertig ($ziel): Build $build in ios/$ordner"
