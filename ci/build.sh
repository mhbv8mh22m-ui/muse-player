#!/bin/bash
set -u
# Match release toolchain: App Store Connect requires Xcode 26 / iOS 26 SDK.
XCODE26=$(ls -d /Applications/Xcode_26*.app 2>/dev/null | sort -V | tail -1 || true)
if [ -n "$XCODE26" ]; then export DEVELOPER_DIR="$XCODE26/Contents/Developer"; echo "Selected $XCODE26"; fi
xcodebuild -version || true
python3 -c "import base64;open('/tmp/icon-512.jpg','wb').write(base64.b64decode(open('assets/icon-512.jpg.b64').read()))"
python3 - <<'PYEOF'
import json, subprocess, os
d='App/Assets.xcassets/AppIcon.appiconset'
data=json.load(open(os.path.join(d,'Contents.json')))
for img in data['images']:
    size=float(img['size'].split('x')[0]); scale=int(img['scale'][0]); px=int(round(size*scale))
    out=os.path.join(d,img['filename'])
    subprocess.run(['sips','-z',str(px),str(px),'/tmp/icon-512.jpg','--out',out],check=True,capture_output=True)
print('icons restored')
import base64 as b64mod
logo=b64mod.b64decode(open('assets/logo.jpg.b64').read())
open('App/Assets.xcassets/Logo.imageset/logo.jpg','wb').write(logo)
open('App/Assets.xcassets/Avatar.imageset/avatar.jpg','wb').write(b64mod.b64decode(open('assets/avatar.jpg.b64').read()))
import glob as g2
for name in ['avatar','avatar-working','avatar-playing','avatar-making']:
    files=sorted(g2.glob(f'assets/{name}-*.b64'),
                 key=lambda f: int(f.rsplit('-',1)[1].split('.')[0]))
    if name=='avatar':
        files=[f for f in files if f.rsplit('-',1)[1].split('.')[0].isdigit()
               and 'working' not in f and 'playing' not in f and 'making' not in f]
    parts=''.join(open(f).read() for f in files)
    open(f'App/{name}.mp4','wb').write(b64mod.b64decode(parts))
tv=b64mod.b64decode(open('assets/tv-icon.jpg.b64').read())
import glob
for layer in glob.glob('App/Assets.xcassets/AppIcon.brandassets/*.imagestack/*.imagestacklayer/Content.imageset'):
    open(layer+'/tv-icon.jpg','wb').write(tv)
import subprocess as sp
for layer in glob.glob('App/Assets.xcassets/AppIcon.brandassets/App Icon - Small.imagestack/*.imagestacklayer/Content.imageset/tv-icon.jpg'):
    sp.run(['sips','-z','240','400',layer,'--out',layer],check=True,capture_output=True)
    _x2=layer.replace('tv-icon.jpg','tv-icon@2x.jpg')
    open(_x2,'wb').write(tv)
    sp.run(['sips','-z','480','800',_x2,'--out',_x2],check=True,capture_output=True)
for _name,_w in [('Top Shelf Image.imageset',1920),('Top Shelf Image Wide.imageset',2320)]:
    for _scale,_suffix in [(1,''),(2,'@2x')]:
        _p='App/Assets.xcassets/AppIcon.brandassets/'+_name+'/top-shelf'+_suffix+'.jpg'
        _sw=_w*_scale
        open(_p,'wb').write(tv)
        sp.run(['sips','-z',str(int(_sw*768/1280)),str(_sw),_p,'--out',_p],check=True,capture_output=True)
        sp.run(['sips','--cropToHeightWidth',str(720*_scale),str(_sw),_p,'--out',_p],check=True,capture_output=True)
print('logo restored')
PYEOF
brew install xcodegen >/dev/null 2>&1 || brew install xcodegen
ls assets/splash-[0-9]*.b64 | sort -V | xargs cat | base64 -d > App/splash.mp4
ls assets/splash-tv-*.b64 | sort -V | xargs cat | base64 -d > App/splash-tv.mp4
xcodegen generate
fail=0
for scheme_dest in "Muse-iOS|generic/platform=iOS" "Muse-tvOS|generic/platform=tvOS" "Muse-macOS|platform=macOS"; do
  scheme="${scheme_dest%%|*}"; dest="${scheme_dest##*|}"
  echo "=== Building $scheme ==="
  xcodebuild -project Muse.xcodeproj -scheme "$scheme" -destination "$dest" CODE_SIGNING_ALLOWED=NO build > "/tmp/$scheme.log" 2>&1
  code=$?
  grep -E "error:" "/tmp/$scheme.log" | head -30 | while IFS= read -r line; do echo "::error::$scheme $line"; done
  tail -5 "/tmp/$scheme.log"
  if [ $code -ne 0 ]; then echo "::error::$scheme BUILD FAILED"; fail=1; else echo "$scheme BUILD SUCCEEDED"; fi
done
echo "=== Running unit tests ==="
xcodebuild -project Muse.xcodeproj -scheme MuseTests -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO test > /tmp/tests.log 2>&1
code=$?
grep -E "error:|failed|XCTAssert" /tmp/tests.log | head -30 | while IFS= read -r line; do echo "::error::Tests $line"; done
grep -E "Test Suite|Executed" /tmp/tests.log | tail -5
if [ $code -ne 0 ]; then echo "::error::TESTS FAILED"; fail=1; else echo "TESTS PASSED"; fi
echo "=== Packaging unsigned IPA for sideloading ==="
APP=$(find ~/Library/Developer/Xcode/DerivedData -path "*Build/Products/*-iphoneos/Muse.app" -type d | head -1)
if [ -n "$APP" ]; then
  mkdir -p /tmp/Payload
  cp -R "$APP" /tmp/Payload/
  (cd /tmp && zip -qry "$GITHUB_WORKSPACE/Muse-unsigned.ipa" Payload)
  echo "IPA packaged: $(du -h "$GITHUB_WORKSPACE/Muse-unsigned.ipa" | cut -f1)"
else
  echo "::error::Muse.app not found for IPA packaging"
fi
exit $fail
