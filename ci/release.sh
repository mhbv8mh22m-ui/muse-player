#!/bin/bash
# Archive iOS + tvOS and upload to TestFlight using App Store Connect API key.
# Required env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY (contents of .p8), TEAM_ID
set -eu
mkdir -p ~/.appstoreconnect/private_keys
printf '%s' "$ASC_PRIVATE_KEY" > ~/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8
python3 -c "import base64;open('/tmp/icon-512.jpg','wb').write(base64.b64decode(open('assets/icon-512.jpg.b64').read()))"
python3 - <<'PYEOF'
import json, subprocess, os
d='App/Assets.xcassets/AppIcon.appiconset'
data=json.load(open(os.path.join(d,'Contents.json')))
for img in data['images']:
    size=float(img['size'].split('x')[0]); scale=int(img['scale'][0]); px=int(round(size*scale))
    subprocess.run(['sips','-z',str(px),str(px),'/tmp/icon-512.jpg','--out',os.path.join(d,img['filename'])],check=True,capture_output=True)
PYEOF
brew install xcodegen >/dev/null 2>&1 || true
# Inject team id
sed -i '' "s/DEVELOPMENT_TEAM: \"\"/DEVELOPMENT_TEAM: \"$TEAM_ID\"/" project.yml
xcodegen generate
AUTH="-authenticationKeyPath $HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8 -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID"
for scheme_dest in "Muse-iOS|generic/platform=iOS" "Muse-tvOS|generic/platform=tvOS"; do
  scheme="${scheme_dest%%|*}"; dest="${scheme_dest##*|}"
  echo "=== Archiving $scheme ==="
  xcodebuild -project Muse.xcodeproj -scheme "$scheme" -destination "$dest" \
    -archivePath "/tmp/$scheme.xcarchive" -allowProvisioningUpdates $AUTH archive
  cat > /tmp/exportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>teamID</key><string>$TEAM_ID</string>
<key>signingStyle</key><string>automatic</string>
<key>uploadSymbols</key><true/>
</dict></plist>
PLIST
  echo "=== Uploading $scheme to TestFlight ==="
  xcodebuild -exportArchive -archivePath "/tmp/$scheme.xcarchive" \
    -exportOptionsPlist /tmp/exportOptions.plist -allowProvisioningUpdates $AUTH
done
echo "ALL UPLOADED"
