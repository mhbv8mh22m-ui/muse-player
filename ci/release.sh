#!/bin/bash
# Archive iOS + tvOS and upload to TestFlight using App Store Connect API key.
# Required env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY (contents of .p8), TEAM_ID
set -eu
for v in ASC_KEY_ID ASC_ISSUER_ID ASC_PRIVATE_KEY TEAM_ID; do
  eval "val=\${$v:-}"
  if [ -z "$val" ]; then echo "::error::Missing required secret $v (GitHub Settings > Secrets > Actions)"; exit 1; fi
done
# Sanitize pasted secrets: strip whitespace; tolerate AuthKey_XXXX.p8 filename as key id
ASC_KEY_ID=$(printf %s "$ASC_KEY_ID" | tr -d '[:space:]' | sed 's/^AuthKey_//; s/\.p8$//')
ASC_ISSUER_ID=$(printf %s "$ASC_ISSUER_ID" | tr -d '[:space:]')
TEAM_ID=$(printf %s "$TEAM_ID" | tr -d '[:space:]')
echo "Key ID length: ${#ASC_KEY_ID}, Issuer length: ${#ASC_ISSUER_ID}, Team length: ${#TEAM_ID}"
xcodebuild -version
mkdir -p ~/.appstoreconnect/private_keys
# Accept the .p8 pasted either as real multiline text or with literal \n escapes
python3 -c "import os; k=os.environ['ASC_PRIVATE_KEY'].replace('\\n','\n'); open(os.path.expanduser('~/.appstoreconnect/private_keys/AuthKey_%s.p8'%os.environ['ASC_KEY_ID']),'w').write(k if k.endswith('\n') else k+'\n')"
chmod 600 ~/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8
grep -q "BEGIN PRIVATE KEY" ~/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8 || { echo "::error::ASC_PRIVATE_KEY does not look like a .p8 private key"; exit 1; }
openssl pkey -in ~/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8 -noout 2>/dev/null || { echo "::error::ASC_PRIVATE_KEY is not a valid EC private key (paste may be truncated)"; exit 1; }
echo "Private key parses OK. If Apple still returns 401, the API key likely lacks Admin role or Key ID/Issuer do not match this .p8."
python3 -c "import base64;open('/tmp/icon-512.jpg','wb').write(base64.b64decode(open('assets/icon-512.jpg.b64').read()))"
python3 - <<'PYEOF'
import json, subprocess, os
d='App/Assets.xcassets/AppIcon.appiconset'
data=json.load(open(os.path.join(d,'Contents.json')))
for img in data['images']:
    size=float(img['size'].split('x')[0]); scale=int(img['scale'][0]); px=int(round(size*scale))
    subprocess.run(['sips','-z',str(px),str(px),'/tmp/icon-512.jpg','--out',os.path.join(d,img['filename'])],check=True,capture_output=True)
# Restore all binary assets from base64 (same as ci/build.sh) — logo, avatar,
# avatar mood videos, tvOS icon layers. Without these the release build would
# ship missing the splash/avatar/logo or fail on missing resources.
import base64 as b64mod, glob
open('App/Assets.xcassets/Logo.imageset/logo.jpg','wb').write(b64mod.b64decode(open('assets/logo.jpg.b64').read()))
open('App/Assets.xcassets/Avatar.imageset/avatar.jpg','wb').write(b64mod.b64decode(open('assets/avatar.jpg.b64').read()))
for name in ['avatar','avatar-working','avatar-playing','avatar-making']:
    files=sorted(glob.glob(f'assets/{name}-*.b64'),
                 key=lambda f: int(f.rsplit('-',1)[1].split('.')[0]))
    if name=='avatar':
        files=[f for f in files if f.rsplit('-',1)[1].split('.')[0].isdigit()
               and 'working' not in f and 'playing' not in f and 'making' not in f]
    open(f'App/{name}.mp4','wb').write(b64mod.b64decode(''.join(open(f).read() for f in files)))
tv=b64mod.b64decode(open('assets/tv-icon.jpg.b64').read())
for layer in glob.glob('App/Assets.xcassets/AppIcon.brandassets/*.imagestack/*.imagestacklayer/Content.imageset'):
    open(layer+'/tv-icon.jpg','wb').write(tv)
for layer in glob.glob('App/Assets.xcassets/AppIcon.brandassets/App Icon - Small.imagestack/*.imagestacklayer/Content.imageset/tv-icon.jpg'):
    subprocess.run(['sips','-z','240','400',layer,'--out',layer],check=True,capture_output=True)
print('assets restored')
PYEOF
ls assets/splash-[0-9]*.b64 | sort -V | xargs cat | base64 -d > App/splash.mp4
ls assets/splash-tv-*.b64 | sort -V | xargs cat | base64 -d > App/splash-tv.mp4
brew install xcodegen >/dev/null 2>&1 || true
# Inject team id and a unique build number (TestFlight rejects duplicate builds)
sed -i '' "s/DEVELOPMENT_TEAM: \".*\"/DEVELOPMENT_TEAM: \"$TEAM_ID\"/" project.yml
# Unique, ever-increasing build number (TestFlight rejects duplicates).
# Offset by 100 so a first release run never collides with a manual build 1.
BUILD_NUMBER=$((100 + ${GITHUB_RUN_NUMBER:-1}))
sed -i '' "s/CURRENT_PROJECT_VERSION: \".*\"/CURRENT_PROJECT_VERSION: \"$BUILD_NUMBER\"/" project.yml
echo "Version: $(grep MARKETING_VERSION project.yml) build $BUILD_NUMBER team $TEAM_ID"
xcodegen generate
AUTH="-authenticationKeyPath $HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8 -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID"
for scheme_dest in "Muse-iOS|generic/platform=iOS" "Muse-tvOS|generic/platform=tvOS"; do
  scheme="${scheme_dest%%|*}"; dest="${scheme_dest##*|}"
  echo "=== Archiving $scheme ==="
  if ! xcodebuild -project Muse.xcodeproj -scheme "$scheme" -destination "$dest" \
    -archivePath "/tmp/$scheme.xcarchive" -allowProvisioningUpdates -allowProvisioningDeviceRegistration $AUTH archive > "/tmp/$scheme-archive.log" 2>&1; then
    tail -100 "/tmp/$scheme-archive.log"
    grep -iE "error:|failed|provisioning|signing|entitlement" "/tmp/$scheme-archive.log" | tail -20 | while IFS= read -r line; do echo "::error::$scheme archive: $line"; done
    exit 65
  fi
  tail -20 "/tmp/$scheme-archive.log"
  cat > /tmp/exportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>teamID</key><string>$TEAM_ID</string>
<key>signingStyle</key><string>automatic</string>
<key>uploadSymbols</key><true/>
<key>stripSwiftSymbols</key><true/>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
  echo "=== Uploading $scheme to TestFlight ==="
  if ! xcodebuild -exportArchive -archivePath "/tmp/$scheme.xcarchive" \
    -exportOptionsPlist /tmp/exportOptions.plist -allowProvisioningUpdates $AUTH > "/tmp/$scheme-export.log" 2>&1; then
    tail -100 "/tmp/$scheme-export.log"
    grep -iE "error:|failed|provisioning|signing|entitlement|upload" "/tmp/$scheme-export.log" | tail -20 | while IFS= read -r line; do echo "::error::$scheme export: $line"; done
    exit 65
  fi
  tail -20 "/tmp/$scheme-export.log"
done
echo "ALL UPLOADED - builds now process in App Store Connect (usually 5-30 min), then add internal testers under TestFlight"
