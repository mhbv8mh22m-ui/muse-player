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
sed -i '' "s/DEVELOPMENT_TEAM: \"\"/DEVELOPMENT_TEAM: \"$TEAM_ID\"/" project.yml
if [ -n "${GITHUB_RUN_NUMBER:-}" ]; then
  sed -i '' "s/CURRENT_PROJECT_VERSION: \"1\"/CURRENT_PROJECT_VERSION: \"$GITHUB_RUN_NUMBER\"/" project.yml
fi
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
