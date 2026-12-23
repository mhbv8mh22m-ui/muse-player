#!/bin/bash
# Archive iOS and/or tvOS and upload to TestFlight using App Store Connect API key.
# Required env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY (contents of .p8), TEAM_ID
# Platform selection (single-platform release, e.g. iOS only):
#   1. RELEASE_PLATFORMS env var if set (ios | tvos | both | ios,tvos), else
#   2. first non-comment token of ci/release-platforms.txt, else
#   3. both.
# The flag file lets a single-platform run be chosen by a normal push,
# without editing .github/workflows/release.yml (which Muse cannot push).
# Release mode (ci/release-mode.txt, or RELEASE_MODE env var):
#   adhoc      iOS: archive -> Ad Hoc direct-install export/publish only.
#              TestFlight export/upload and the ASC group wait are skipped,
#              so an account-side TestFlight problem cannot block the
#              direct-install link. tvOS (if selected) still goes to
#              TestFlight exactly as before.
#   testflight archive -> TestFlight upload + ASC group wait, plus the
#              Ad Hoc export afterwards (TF_ADHOC=0 disables that part).
# Flip the marker file and push to switch modes; no workflow edit needed.
set -eu
for v in ASC_KEY_ID ASC_ISSUER_ID ASC_PRIVATE_KEY TEAM_ID; do
  eval "val=\${$v:-}"
  if [ -z "$val" ]; then echo "::error::Missing required secret $v (GitHub Settings > Secrets > Actions)"; exit 1; fi
done
# Sanitize pasted secrets: strip whitespace; tolerate AuthKey_XXXX.p8 filename as key id
ASC_KEY_ID=$(printf %s "$ASC_KEY_ID" | tr -d '[:space:]' | sed 's/^AuthKey_//; s/\.p8$//')
ASC_ISSUER_ID=$(printf %s "$ASC_ISSUER_ID" | tr -d '[:space:]')
TEAM_ID=$(printf %s "$TEAM_ID" | tr -d '[:space:]')
export ASC_KEY_ID ASC_ISSUER_ID TEAM_ID
echo "Key ID length: ${#ASC_KEY_ID} (expect 10), Issuer length: ${#ASC_ISSUER_ID} (expect 36), Team length: ${#TEAM_ID} (expect 10)"
# --- Platform selection: ios only / tvos only / both (see header) ---
RELEASE_PLATFORMS_RAW="${RELEASE_PLATFORMS:-}"
if [ -z "$RELEASE_PLATFORMS_RAW" ] && [ -f ci/release-platforms.txt ]; then
  RELEASE_PLATFORMS_RAW=$(grep -v '^[[:space:]]*#' ci/release-platforms.txt | grep -v '^[[:space:]]*$' | head -1 || true)
fi
RELEASE_PLATFORMS_RESOLVED=$(printf %s "${RELEASE_PLATFORMS_RAW:-both}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')
case "$RELEASE_PLATFORMS_RESOLVED" in
  ios)        SCHEME_LIST="Muse-iOS|generic/platform=iOS"; PLATFORMS_CSV="IOS"; PLATFORMS_LABEL="iOS" ;;
  tvos)       SCHEME_LIST="Muse-tvOS|generic/platform=tvOS"; PLATFORMS_CSV="TV_OS"; PLATFORMS_LABEL="tvOS" ;;
  both|all|ios,tvos|tvos,ios)
              RELEASE_PLATFORMS_RESOLVED="both"
              SCHEME_LIST="Muse-iOS|generic/platform=iOS Muse-tvOS|generic/platform=tvOS"
              PLATFORMS_CSV="IOS,TV_OS"; PLATFORMS_LABEL="iOS + tvOS" ;;
  *) echo "::error::RELEASE_PLATFORMS='$RELEASE_PLATFORMS_RAW' invalid; use ios, tvos or both (env var or ci/release-platforms.txt)"; exit 1 ;;
esac
export RELEASE_PLATFORMS_RESOLVED PLATFORMS_CSV PLATFORMS_LABEL
# --- Release mode: adhoc (direct install only) vs testflight (default) ---
RELEASE_MODE_RAW="${RELEASE_MODE:-}"
if [ -z "$RELEASE_MODE_RAW" ] && [ -f ci/release-mode.txt ]; then
  RELEASE_MODE_RAW=$(grep -v '^[[:space:]]*#' ci/release-mode.txt | grep -v '^[[:space:]]*$' | head -1 || true)
fi
RELEASE_MODE=$(printf %s "${RELEASE_MODE_RAW:-testflight}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')
case "$RELEASE_MODE" in
  adhoc) ;;
  testflight|tf) RELEASE_MODE="testflight" ;;
  *) echo "::error::RELEASE_MODE='$RELEASE_MODE_RAW' invalid; use adhoc or testflight (env var or ci/release-mode.txt)"; exit 1 ;;
esac
# Ad Hoc direct install is iOS-only. A tvOS-only run keeps the exact old
# TestFlight behaviour instead of silently producing nothing installable.
if [ "$RELEASE_MODE" = "adhoc" ] && [ "$RELEASE_PLATFORMS_RESOLVED" = "tvos" ]; then
  echo "::warning::RELEASE mode=adhoc has no tvOS direct install; tvOS-only run falls back to testflight mode"
  RELEASE_MODE="testflight"
fi
export RELEASE_MODE
echo "::notice::RELEASE platforms=$RELEASE_PLATFORMS_RESOLVED ($PLATFORMS_LABEL) mode=$RELEASE_MODE"
echo "- Release platforms: $PLATFORMS_LABEL" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
# App Store Connect requires apps built with the iOS 26 SDK (Xcode 26+).
# The macos-15 runner defaults to Xcode 16.4 but also has Xcode 26.x
# installed; select the newest 26.x explicitly.
XCODE26=$(ls -d /Applications/Xcode_26*.app 2>/dev/null | sort -V | tail -1 || true)
if [ -n "$XCODE26" ]; then
  export DEVELOPER_DIR="$XCODE26/Contents/Developer"
  echo "Selected $XCODE26"
else
  echo "::error::No Xcode 26 found on this runner (App Store Connect rejects iOS 18.5 SDK builds); switch release workflow runs-on to macos-26"
  ls /Applications | grep -i xcode || true
  exit 1
fi
xcodebuild -version
mkdir -p ~/.appstoreconnect/private_keys
# Accept the .p8 pasted either as real multiline text or with literal \n escapes
python3 -c "import os; k=os.environ['ASC_PRIVATE_KEY'].replace('\\n','\n'); open(os.path.expanduser('~/.appstoreconnect/private_keys/AuthKey_%s.p8'%os.environ['ASC_KEY_ID']),'w').write(k if k.endswith('\n') else k+'\n')"
chmod 600 ~/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8
grep -q "BEGIN PRIVATE KEY" ~/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8 || { echo "::error::ASC_PRIVATE_KEY does not look like a .p8 private key"; exit 1; }
openssl pkey -in ~/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8 -noout 2>/dev/null || { echo "::error::ASC_PRIVATE_KEY is not a valid EC private key (paste may be truncated)"; exit 1; }
echo "Private key parses OK."
# Manual signing via ASC API, FALLBACK ONLY (see signing strategy below).
# It must not run before cloud-signed export.
setup_manual_signing() {
# $1: appstore (default, TF fallback) | adhoc (iOS Ad Hoc direct install)
export MANUAL_PROFILE_KIND="${1:-appstore}"
python3 - <<'PYEOF'
# --- Manual signing setup via App Store Connect API -------------------------
# Automatic signing cannot create a tvOS provisioning profile when the team
# has no registered devices. Instead, with the Admin ASC key we:
#   1. create a fresh Apple Distribution certificate (private key stays on
#      this ephemeral runner; older distribution certs are revoked only when
#      needed to stay under Apple's limit, oldest first),
#   2. (re)create App Store provisioning profiles for iOS app, iOS widget
#      and tvOS app (same-named old profiles are deleted first),
#   3. install the profiles and write /tmp/signing.env for the shell steps.
# Idempotent: safe to run on every release.
import base64, json, os, secrets, subprocess, sys, time
import urllib.request, urllib.error, urllib.parse

API = "https://api.appstoreconnect.apple.com/v1"
kid, iss = os.environ['ASC_KEY_ID'], os.environ['ASC_ISSUER_ID']
key_path = os.path.expanduser(f"~/.appstoreconnect/private_keys/AuthKey_{kid}.p8")

def b64(b): return base64.urlsafe_b64encode(b).rstrip(b'=').decode()
def make_jwt():
    now = int(time.time())
    head = b64(json.dumps({"alg":"ES256","kid":kid,"typ":"JWT"}).encode())
    body = b64(json.dumps({"iss":iss,"iat":now,"exp":now+900,"aud":"appstoreconnect-v1"}).encode())
    msg = f"{head}.{body}".encode()
    der = subprocess.run(['openssl','dgst','-sha256','-sign',key_path],
                         input=msg, capture_output=True, check=True).stdout
    assert der[0] == 0x30
    i = 2
    def read_int(d, i):
        assert d[i] == 0x02
        ln = d[i+1]; v = d[i+2:i+2+ln].lstrip(b'\x00').rjust(32, b'\x00')
        return v, i+2+ln
    r, i = read_int(der, i); s, i = read_int(der, i)
    return f"{head}.{body}.{b64(r+s)}"
JWT = make_jwt()

class ASCError(Exception):
    def __init__(self, code, detail): super().__init__(f"HTTP {code}: {detail}"); self.code = code

def api(method, path, payload=None):
    req = urllib.request.Request(API + path, method=method,
        data=json.dumps(payload).encode() if payload is not None else None,
        headers={"Authorization": f"Bearer {JWT}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read()
            return resp.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        raise ASCError(e.code, e.read().decode(errors='replace')[:600])

def get_all(path):
    out, url = [], path
    while url:
        _, data = api('GET', url)
        out += data.get('data', [])
        nxt = (data.get('links') or {}).get('next')
        url = nxt[len(API):] if nxt and nxt.startswith(API) else None
    return out

try:
    # Preflight (also proves key/issuer/.p8 belong together)
    api('GET', '/apps?limit=1')
    print("ASC API preflight HTTP 200 - key ID/issuer/.p8 match.")

    # --- bundle IDs ---
    def bundle_id(identifier):
        q = urllib.parse.quote(identifier)
        items = get_all(f'/bundleIds?filter[identifier]={q}&limit=200')
        exact = [b for b in items if b['attributes'].get('identifier') == identifier]
        if not exact:
            raise ASCError(404, f"Bundle ID {identifier} not found in developer account; "
                                "create it in Certificates, Identifiers & Profiles first")
        exact.sort(key=lambda b: 0 if b['attributes'].get('platform') == 'UNIVERSAL' else 1)
        b = exact[0]
        try:
            caps = get_all(f"/bundleIds/{b['id']}/bundleIdCapabilities?limit=200")
            kinds = sorted(c['attributes'].get('capabilityType','?') for c in caps)
            print(f"{identifier} capabilities: {', '.join(kinds) or 'none'}")
        except ASCError as e:
            print(f"::warning::could not list capabilities for {identifier}: {e}")
        return b['id']
    main_bid = bundle_id('com.liujie.muse.player')
    widget_bid = bundle_id('com.liujie.muse.player.widget')

    ADHOC = os.environ.get('MANUAL_PROFILE_KIND') == 'adhoc'
    DEVICES = []
    if ADHOC:
        # Ad Hoc profile must list every device allowed to install.
        # Devices come from the developer account (registered UDIDs);
        # none registered = Ad Hoc impossible, fail with a clear error.
        DEVICES = get_all('/devices?filter[platform]=IOS&filter[status]=ENABLED&limit=200')
        if not DEVICES:
            raise ASCError(404, 'Ad Hoc: no ENABLED iOS devices registered in '
                                'developer account; register the iPhone UDID in '
                                'Certificates, Identifiers & Profiles > Devices first')
        print('::notice::ADHOC devices=' + str(len(DEVICES)) + ' [' + ', '.join(
            (d['attributes'].get('name') or '?') + '/' +
            (d['attributes'].get('model') or d['attributes'].get('deviceClass') or '?')
            for d in DEVICES) + ']')
        PROFILES = [
            ('PROFILE_IOS',    'Muse One iOS Ad Hoc',    'IOS_APP_ADHOC', main_bid),
            ('PROFILE_WIDGET', 'Muse One Widget Ad Hoc', 'IOS_APP_ADHOC', widget_bid),
        ]
    else:
        PROFILES = [  # env var, base name, profile type, bundle id resource
            ('PROFILE_IOS',    'Muse One iOS App Store',    'IOS_APP_STORE',  main_bid),
            ('PROFILE_WIDGET', 'Muse One Widget App Store', 'IOS_APP_STORE',  widget_bid),
            ('PROFILE_TVOS',   'Muse One tvOS App Store',   'TVOS_APP_STORE', main_bid),
        ]
        # Single-platform release: only create profiles for the platform(s)
        # being built (iOS-only must not churn tvOS profiles, and vice versa).
        _sel = os.environ.get('RELEASE_PLATFORMS_RESOLVED', 'both')
        if _sel == 'ios':
            PROFILES = [p for p in PROFILES if p[2] == 'IOS_APP_STORE']
        elif _sel == 'tvos':
            PROFILES = [p for p in PROFILES if p[2] == 'TVOS_APP_STORE']
    # Delete same-named old profiles so recreation is idempotent
    existing = get_all('/profiles?filter[profileType]=IOS_APP_STORE,TVOS_APP_STORE,IOS_APP_ADHOC&limit=200')
    our_names = {p[1] for p in PROFILES}
    for p in existing:
        if p['attributes'].get('name') in our_names:
            api('DELETE', f"/profiles/{p['id']}")
            print(f"deleted old profile {p['attributes']['name']}")

    # --- distribution certificate ---
    # Only ever touch legacy IOS_DISTRIBUTION certs here. DISTRIBUTION certs
    # are Apple-managed cloud-signing certs; revoking one can make the
    # TestFlight builds it signed uninstallable.
    certs = [c for c in get_all('/certificates?limit=200')
             if c['attributes'].get('certificateType') == 'IOS_DISTRIBUTION']
    certs.sort(key=lambda c: c['attributes'].get('expirationDate') or '')
    # Only revoke when at Apple's distribution-certificate limit (3).
    # Revoking a cert invalidates its provisioning profiles and can make
    # TestFlight builds signed with it uninstallable, so never revoke
    # proactively just to keep the list short.
    while len(certs) >= 3:
        old = certs.pop(0)
        api('DELETE', f"/certificates/{old['id']}")
        print(f"revoked oldest distribution certificate "
              f"{old['attributes'].get('displayName')} exp {old['attributes'].get('expirationDate')}")
    subprocess.run(['openssl','req','-new','-newkey','rsa:2048','-nodes',
                    '-keyout','/tmp/dist.key','-out','/tmp/dist.csr',
                    '-subj','/CN=Muse One Distribution'], check=True, capture_output=True)
    csr = open('/tmp/dist.csr').read()
    cert = None
    for ctype in ('IOS_DISTRIBUTION',):
        try:
            _, data = api('POST', '/certificates', {'data': {
                'type': 'certificates',
                'attributes': {'certificateType': ctype, 'csrContent': csr}}})
            cert = data['data']; break
        except ASCError as e:
            print(f"::warning::certificate type {ctype} failed: {e}")
    if cert is None:
        raise ASCError(0, 'could not create distribution certificate (limit reached?)')
    print(f"created distribution certificate {cert['attributes'].get('displayName')} "
          f"({cert['attributes'].get('certificateType')}) exp {cert['attributes'].get('expirationDate')}")
    open('/tmp/dist.cer','wb').write(base64.b64decode(cert['attributes']['certificateContent']))
    subprocess.run(['openssl','x509','-inform','DER','-in','/tmp/dist.cer','-out','/tmp/dist.pem'],
                   check=True, capture_output=True)
    p12_pass = secrets.token_hex(16)
    subprocess.run(['openssl','pkcs12','-export','-inkey','/tmp/dist.key','-in','/tmp/dist.pem',
                    '-out','/tmp/dist.p12','-passout',f'pass:{p12_pass}'],
                   check=True, capture_output=True)
    open('/tmp/dist.p12.pass','w').write(p12_pass)
    os.chmod('/tmp/dist.key', 0o600); os.chmod('/tmp/dist.p12', 0o600)

    # --- profiles ---
    prof_dirs = [os.path.expanduser('~/Library/MobileDevice/Provisioning Profiles'),
                 os.path.expanduser('~/Library/Developer/Xcode/UserData/Provisioning Profiles')]
    for d in prof_dirs: os.makedirs(d, exist_ok=True)
    env = {}
    for env_var, name, ptype, bid in PROFILES:
        created = None
        for attempt_name in (name, f"{name} {os.environ.get('GITHUB_RUN_NUMBER','')}".strip()):
            try:
                rel = {
                    'bundleId': {'data': {'type': 'bundleIds', 'id': bid}},
                    'certificates': {'data': [{'type': 'certificates', 'id': cert['id']}]}}
                if ADHOC:
                    rel['devices'] = {'data': [{'type': 'devices', 'id': d['id']}
                                               for d in DEVICES]}
                _, data = api('POST', '/profiles', {'data': {
                    'type': 'profiles',
                    'attributes': {'name': attempt_name, 'profileType': ptype},
                    'relationships': rel}})
                created = data['data']; name = attempt_name; break
            except ASCError as e:
                if e.code == 409 and attempt_name == name:
                    print(f"::warning::profile name {name} still taken, retrying with suffix")
                    continue
                raise
        attrs = created['attributes']
        blob = base64.b64decode(attrs['profileContent'])
        for d in prof_dirs:
            open(os.path.join(d, attrs['uuid'] + '.mobileprovision'), 'wb').write(blob)
        print(f"profile {name} beta-reports-active in profile: "
              f"{b'beta-reports-active' in blob}")
        env[env_var] = name
        print(f"created profile {name} ({ptype}) exp {attrs.get('expirationDate')}")
    with open('/tmp/signing.env', 'w') as f:
        for k, v in env.items():
            f.write(f"{k}='{v}'\n")
    print("manual signing setup complete")
except ASCError as e:
    print(f"::error::ASC signing setup failed: {e}")
    sys.exit(1)
PYEOF

# Import the distribution certificate into a temporary keychain
KC=/tmp/muse-build.keychain-db
KP=$(openssl rand -hex 16)
security delete-keychain "$KC" 2>/dev/null || true
security create-keychain -p "$KP" "$KC"
security set-keychain-settings -lut 21600 "$KC"
security unlock-keychain -p "$KP" "$KC"
security list-keychains -d user -s "$KC" login.keychain-db
security import /tmp/dist.p12 -k "$KC" -P "$(cat /tmp/dist.p12.pass)" -T /usr/bin/codesign -T /usr/bin/security
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KP" "$KC" >/dev/null
trap 'security delete-keychain "$KC" 2>/dev/null; rm -f /tmp/dist.key /tmp/dist.p12 /tmp/dist.p12.pass' EXIT
IDENTITY_HASH=$(security find-identity -v -p codesigning "$KC" | awk '/Distribution/{print $2; exit}')
if [ -z "$IDENTITY_HASH" ]; then
  security find-identity -v -p codesigning "$KC" || true
  echo "::error::distribution identity not found in temporary keychain"; exit 1
fi
echo "manual signing identity $IDENTITY_HASH"
set -a; . /tmp/signing.env; set +a
export IDENTITY_HASH
}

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
    _x2=layer.replace('tv-icon.jpg','tv-icon@2x.jpg')
    open(_x2,'wb').write(tv)
    subprocess.run(['sips','-z','480','800',_x2,'--out',_x2],check=True,capture_output=True)
for _name,_w in [('Top Shelf Image.imageset',1920),('Top Shelf Image Wide.imageset',2320)]:
    for _scale,_suffix in [(1,''),(2,'@2x')]:
        _p='App/Assets.xcassets/AppIcon.brandassets/'+_name+'/top-shelf'+_suffix+'.jpg'
        _sw=_w*_scale
        open(_p,'wb').write(tv)
        subprocess.run(['sips','-z',str(int(_sw*768/1280)),str(_sw),_p,'--out',_p],check=True,capture_output=True)
        subprocess.run(['sips','--cropToHeightWidth',str(720*_scale),str(_sw),_p,'--out',_p],check=True,capture_output=True)
for _f in ['App/Assets.xcassets/Logo.imageset/logo.jpg',
           'App/Assets.xcassets/Avatar.imageset/avatar.jpg',
           'App/avatar.mp4','App/avatar-working.mp4',
           'App/avatar-playing.mp4','App/avatar-making.mp4']:
    assert os.path.getsize(_f) > 0, f'restored asset empty: {_f}'
print('assets restored')
PYEOF
set -o pipefail
ls assets/splash-[0-9]*.b64 | sort -V | xargs cat | base64 -d > App/splash.mp4
ls assets/splash-tv-*.b64 | sort -V | xargs cat | base64 -d > App/splash-tv.mp4
set +o pipefail
[ -s App/splash.mp4 ] && [ -s App/splash-tv.mp4 ] || { echo "::error::splash asset restore produced empty file"; exit 1; }
brew install xcodegen >/dev/null 2>&1 || true
command -v xcodegen >/dev/null || { echo "::error::xcodegen unavailable"; exit 1; }
# Inject team id and a unique build number (TestFlight rejects duplicate builds)
sed -i '' "s/DEVELOPMENT_TEAM: \".*\"/DEVELOPMENT_TEAM: \"$TEAM_ID\"/" project.yml
# Unique, ever-increasing build number (TestFlight rejects duplicates).
# Offset by 100 so a first release run never collides with a manual build 1.
# Attempt-aware: re-running a failed run keeps GITHUB_RUN_NUMBER, so a
# plain 100+run_number would re-upload the same build number and ASC
# would reject it as duplicate. run_number*10+attempt stays monotonic
# (attempts per run are <10 in practice) and always increases.
BUILD_NUMBER=$((100 + ${GITHUB_RUN_NUMBER:-1} * 10 + ${GITHUB_RUN_ATTEMPT:-1}))
export BUILD_NUMBER
sed -i '' "s/CURRENT_PROJECT_VERSION: \".*\"/CURRENT_PROJECT_VERSION: \"$BUILD_NUMBER\"/" project.yml
grep -q "DEVELOPMENT_TEAM: \"$TEAM_ID\"" project.yml || { echo "::error::TEAM_ID injection into project.yml failed"; exit 1; }
grep -q "CURRENT_PROJECT_VERSION: \"$BUILD_NUMBER\"" project.yml || { echo "::error::build number injection into project.yml failed"; exit 1; }
echo "Version: $(grep MARKETING_VERSION project.yml) build $BUILD_NUMBER team $TEAM_ID"

# Signing strategy (changed after builds 114-116 uploaded VALID but
# TestFlight refused to install them: "app not available for your Apple
# Account", on both iPhone and Apple TV):
#   * The only build that ever installed (1.0 build 1) was signed by Xcode
#     automatic/cloud signing. Every uninstallable build was signed with a
#     fresh manually-created distribution certificate + API-created App
#     Store profile, and each run also revoked an older distribution cert.
#   * So: archive WITH automatic signing exactly like 1.0 build 1
#     (-allowProvisioningUpdates -allowProvisioningDeviceRegistration,
#     Admin ASC key) and cloud-sign at export time with the Admin ASC
#     key (Apple-managed distribution certificate + profile, including the
#     beta entitlement TestFlight requires).
#   * Manual signing remains only as a fallback if cloud-signed export
#     fails, and its setup now runs ONLY then. Before this fix it ran
#     first, installing API-created profiles + a fresh manual cert on the
#     runner, so 'automatic' export could reuse them (API-created App
#     Store profiles lack beta-reports-active -> build shows in
#     TestFlight but install fails), and every run churned/revoked
#     distribution certs. Cloud export is destination=upload direct
#     (1.0 style; see export block below). Routine diagnostics no
#     longer use ::notice:: (annotation cap hid the signing path in
#     run #17).
xcodegen generate
# Fail fast: prove ASC key/issuer/.p8 work and this build number is not
# already in ASC (duplicate = guaranteed rejection after a long archive).
python3 - <<'PYEOF'
import base64, json, os, subprocess, sys, time, urllib.request, urllib.error, urllib.parse
API="https://api.appstoreconnect.apple.com/v1"
kid,iss=os.environ['ASC_KEY_ID'],os.environ['ASC_ISSUER_ID']
kp=os.path.expanduser(f"~/.appstoreconnect/private_keys/AuthKey_{kid}.p8")
def b64(b): return base64.urlsafe_b64encode(b).rstrip(b'=').decode()
now=int(time.time())
head=b64(json.dumps({"alg":"ES256","kid":kid,"typ":"JWT"}).encode())
body=b64(json.dumps({"iss":iss,"iat":now,"exp":now+900,"aud":"appstoreconnect-v1"}).encode())
der=subprocess.run(['openssl','dgst','-sha256','-sign',kp],input=f"{head}.{body}".encode(),capture_output=True,check=True).stdout
i=2
def ri(d,i):
    ln=d[i+1]; return d[i+2:i+2+ln].lstrip(b'\x00').rjust(32,b'\x00'),i+2+ln
r,i=ri(der,i); sg,i=ri(der,i)
jwt=f"{head}.{body}.{b64(r+sg)}"
def get(path):
    req=urllib.request.Request(API+path,headers={"Authorization":f"Bearer {jwt}"})
    with urllib.request.urlopen(req,timeout=60) as resp: return json.loads(resp.read())
def patch(path,payload):
    req=urllib.request.Request(API+path,method='PATCH',
        data=json.dumps(payload).encode(),
        headers={"Authorization":f"Bearer {jwt()}","Content-Type":"application/json"})
    with urllib.request.urlopen(req,timeout=60) as resp:
        raw=resp.read(); return json.loads(raw) if raw else {}
try:
    apps=get('/apps?filter[bundleId]='+urllib.parse.quote('com.liujie.muse.player'))['data']
    if not apps:
        print("::error::ASC preflight: app com.liujie.muse.player not found"); sys.exit(1)
    bn=os.environ['BUILD_NUMBER']
    dup=get(f"/builds?filter[app]={apps[0]['id']}&filter[version]={bn}&limit=10")['data']
    # Same build number on the other platform is fine; only same-platform
    # duplicates reject. Platform needs preReleaseVersion include to tell.
    if dup:
        print(f"::warning::ASC already has {len(dup)} build(s) numbered {bn} "
              "(other platform is OK; same platform will reject as duplicate)")
    # Certificate cleanup + inventory. Every automatic-signed archive on an
    # ephemeral runner mints a fresh DEVELOPMENT certificate whose private
    # key dies with the runner, so they pile up until Apple refuses new
    # ones ("Choose a certificate to revoke. Your account has reached the
    # maximum number of certificates." - run #51, 10 DEVELOPMENT + 1
    # IOS_DEVELOPMENT accumulated). Revoke all development certificates in
    # preflight; the archive below creates the one it needs. Development
    # certs sign nothing that ships, so this cannot break TestFlight/Ad
    # Hoc installs. DISTRIBUTION (cloud signing) and IOS_DISTRIBUTION
    # certs are NEVER touched here: revoking one can make builds it
    # signed uninstallable.
    try:
        certs=get('/certificates?limit=200')['data']
        # Hard allow-list: ONLY these two development types may ever be
        # revoked here. DISTRIBUTION (Apple-managed cloud signing) and
        # IOS_DISTRIBUTION certs are never touched by cleanup; revoking
        # one can make builds it signed uninstallable.
        DEV_TYPES=('DEVELOPMENT','IOS_DEVELOPMENT')
        dev=[c for c in certs if c['attributes'].get('certificateType')
             in DEV_TYPES]
        revoked=0; revoke_failed=[]
        for c in dev:
            ctype=c['attributes'].get('certificateType')
            if ctype not in DEV_TYPES:  # defense in depth, unreachable
                print(f"::warning::CERTS refusing to revoke non-development "
                      f"certificate type {ctype}")
                continue
            req=urllib.request.Request(API+f"/certificates/{c['id']}",
                method='DELETE',headers={"Authorization":f"Bearer {jwt}"})
            try:
                with urllib.request.urlopen(req,timeout=60): pass
                revoked+=1
            except Exception as e:
                # One failure must not stop the rest of the cleanup.
                revoke_failed.append(c['attributes'].get('serialNumber'))
                print(f"::warning::revoke development certificate "
                      f"{c['attributes'].get('serialNumber')} failed: {e}")
        if dev:
            print(f"::notice::CERTS cleaned development certs: revoked "
                  f"{revoked}/{len(dev)} (archive will mint a fresh one)")
            certs=get('/certificates?limit=200')['data']
            remaining_dev=[c for c in certs
                if c['attributes'].get('certificateType') in DEV_TYPES]
            if revoked==0 and remaining_dev:
                print(f"::warning::CERTS-ALERT revoked 0/{len(dev)} "
                      f"development certificates and {len(remaining_dev)} "
                      "remain - the account may still be at Apple's "
                      "certificate maximum and the archive below may fail "
                      "with 'maximum number of certificates'. Check the "
                      "ASC key has Admin role, or revoke development "
                      "certificates manually at developer.apple.com > "
                      "Certificates. Distribution certificates were NOT "
                      "touched.")
            elif remaining_dev:
                print(f"::warning::CERTS partial cleanup: "
                      f"{len(remaining_dev)} development certificate(s) "
                      f"remain (failed serials: {revoke_failed}); archive "
                      "proceeds, watch for maximum-certificates error")
        desc=[]
        for c in certs:
            a=c['attributes']
            desc.append(f"{a.get('certificateType')}:{a.get('displayName')}"
                        f":exp={a.get('expirationDate')}:serial={a.get('serialNumber')}")
        print(f"::notice::CERTS count={len(certs)} ["+'; '.join(desc)+"]")
    except Exception as e:
        print(f"::warning::CERTS-ALERT certificate cleanup/list failed "
              f"entirely: {e} - if development certificates are at Apple's "
              "maximum, the archive below will fail; distribution "
              "certificates were NOT touched")
    _mode=os.environ.get('RELEASE_MODE','testflight')
    print(f"::notice::ASC preflight OK, build {bn} mode={_mode} "
          + ("(Ad Hoc direct install; TestFlight skipped)"
             if _mode=='adhoc' else "(uploading to TestFlight)"))
except urllib.error.HTTPError as e:
    print(f"::error::ASC preflight HTTP {e.code}: key/issuer/.p8 mismatch or key lacks Admin role")
    sys.exit(1)
PYEOF
# Force Xcode to generate fresh cloud-managed profiles at export: remove any
# locally installed provisioning profiles so automatic signing cannot reuse
# API-created manual profiles (which lack beta-reports-active).
rm -f "$HOME/Library/MobileDevice/Provisioning Profiles"/*.mobileprovision       "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision 2>/dev/null || true
AUTH="-authenticationKeyPath $HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8 -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID"
# SCHEME_LIST is space-separated scheme|destination pairs (platform selection
# at the top); word splitting here is intentional.
for scheme_dest in $SCHEME_LIST; do
  scheme="${scheme_dest%%|*}"; dest="${scheme_dest##*|}"
  # iOS: archive WITH automatic signing (1.0 build 1 style).
  # tvOS: archive UNSIGNED, then cloud-sign at export (destination=upload
  # below). Automatic-signed tvOS archive needs a development provisioning
  # profile, which the team cannot generate (no registered Apple TV
  # device); unsigned archive skips that entirely and exportArchive with
  # automatic signing + Admin ASC key creates the cloud-managed App Store
  # profile (beta-reports-active) and signs app + nested frameworks.
  # Strong kernel (MPVKit, whose nested frameworks export failed to
  # re-sign in run #22) is removed; only VLCKit remains nested.
  if [ "$scheme" = "Muse-tvOS" ]; then
    ARCHIVE_LABEL="unsigned archive, cloud-sign at export"
    ARCHIVE_SIGN_ARGS="CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="
  else
    ARCHIVE_LABEL="automatic signing, 1.0 style"
    ARCHIVE_SIGN_ARGS="-allowProvisioningUpdates -allowProvisioningDeviceRegistration $AUTH"
  fi
  echo "=== Archiving $scheme ($ARCHIVE_LABEL) ==="
  if ! xcodebuild -project Muse.xcodeproj -scheme "$scheme" -destination "$dest" \
    -archivePath "/tmp/$scheme.xcarchive" archive \
    $ARCHIVE_SIGN_ARGS > "/tmp/$scheme-archive.log" 2>&1; then
    tail -100 "/tmp/$scheme-archive.log"
    grep -iE "error:|ITMS" "/tmp/$scheme-archive.log" | grep -viE "dSYM|Upload Symbols" | tail -8 | while IFS= read -r line; do echo "::error::$scheme archive: $line"; done
    exit 65
  fi
  tail -20 "/tmp/$scheme-archive.log"
  # Package diagnostics: bundle id / version / minimum OS / architectures /
  # entitlements keys, so an uninstallable build can be diagnosed from the
  # run annotations alone.
  APP_PATH=$(find "/tmp/$scheme.xcarchive/Products/Applications" -maxdepth 1 -name '*.app' | head -1)
  if [ -n "$APP_PATH" ]; then
    PB=/usr/libexec/PlistBuddy
    echo "$scheme bundle=$($PB -c 'Print :CFBundleIdentifier' "$APP_PATH/Info.plist" 2>/dev/null) version=$($PB -c 'Print :CFBundleShortVersionString' "$APP_PATH/Info.plist" 2>/dev/null) build=$($PB -c 'Print :CFBundleVersion' "$APP_PATH/Info.plist" 2>/dev/null) minOS=$($PB -c 'Print :MinimumOSVersion' "$APP_PATH/Info.plist" 2>/dev/null) family=$($PB -c 'Print :UIDeviceFamily' "$APP_PATH/Info.plist" 2>/dev/null | tr '\n' ' ')"
    EXE=$($PB -c 'Print :CFBundleExecutable' "$APP_PATH/Info.plist" 2>/dev/null || true)
    [ -n "$EXE" ] && echo "$scheme archs=$(lipo -archs "$APP_PATH/$EXE" 2>/dev/null)"
    for xcent in "$APP_PATH/archived-expanded-entitlements.xcent" "$APP_PATH"/*.xcent; do
      [ -f "$xcent" ] && echo "$scheme entitlements: $(grep -oE '<key>[^<]+</key>' "$xcent" | tr '\n' ' ')"
    done
  fi
  # Nested-code signing: iOS archive is automatic-signed; tvOS archive is
  # unsigned and cloud export must sign nested frameworks. Do NOT ad-hoc
  # re-sign them here (that broke the distribution signature chain).
  # inspect_ipa below still hard-fails if any nested code in the
  # manual-fallback IPA is not Apple Distribution signed.
  if [ -n "$APP_PATH" ] && [ -d "$APP_PATH/Frameworks" ]; then
    echo "::notice::$scheme archive nested frameworks: $(find "$APP_PATH/Frameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) | wc -l | tr -d ' ') ($ARCHIVE_LABEL)"
  fi
  # Ad Hoc mode: iOS archive is done; skip TestFlight export/upload so a
  # TestFlight-side account problem cannot block the direct-install link.
  # The Ad Hoc export below reuses this archive. tvOS never takes this
  # branch (mode resolution already fell back for tvOS-only runs, and a
  # both-platform run still uploads tvOS to TestFlight as before).
  if [ "$RELEASE_MODE" = "adhoc" ] && [ "$scheme" = "Muse-iOS" ]; then
    echo "::notice::RELEASE mode=adhoc: skipping TestFlight export/upload for $scheme; Ad Hoc direct-install export runs after the archive loop"
    continue
  fi
  # altool platform enum is appletvos, NOT tvos (invalid -t value made
  # tvOS uploads fail to land while the run still went green pre-guard).
  if [ "$scheme" = "Muse-tvOS" ]; then APP_PROFILE_NAME="Muse One tvOS App Store"; ALTOOL_TYPE=appletvos; else APP_PROFILE_NAME="Muse One iOS App Store"; ALTOOL_TYPE=ios; fi
  # Cloud export is destination=upload direct (1.0 build 1 style), NOT
  # export-to-local-IPA + altool. Build 411 proved package/entitlements/
  # group/tester/internal-state all healthy yet install still refused;
  # the only remaining pipeline difference from the one installable build
  # was local-IPA + altool vs Xcode direct upload. Trade-off: no local IPA
  # to inspect signer/beta-reports-active before upload; instead require
  # xcodebuild's explicit upload-success output below and rely on the
  # ASC VALID + internal-ready gate after upload (fail closed).
  # inspect_ipa/upload_ipa remain for the manual-signing fallback only.
  inspect_ipa() { # $1=export dir, $2=label ; prints one ::notice:: with signer+beta
    IPA=$(find "$1" -maxdepth 1 -name '*.ipa' | head -1)
    if [ -z "$IPA" ]; then echo "::error::$scheme $2 export produced no IPA"; return 1; fi
    rm -rf /tmp/inspect-app && mkdir -p /tmp/inspect-app
    (cd /tmp/inspect-app && unzip -q "$IPA") || { echo "::error::$scheme IPA unzip failed"; return 1; }
    APPDIR=$(find /tmp/inspect-app/Payload -maxdepth 1 -name '*.app' | head -1)
    BETA="unknown"; PROFILE_NAME="unknown"; SIGNER="unknown"
    if [ -n "$APPDIR" ] && [ -f "$APPDIR/embedded.mobileprovision" ]; then
      security cms -D -i "$APPDIR/embedded.mobileprovision" > /tmp/emb.plist 2>/dev/null || true
      BETA=$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:beta-reports-active' /tmp/emb.plist 2>/dev/null || echo MISSING)
      PROFILE_NAME=$(/usr/libexec/PlistBuddy -c 'Print :Name' /tmp/emb.plist 2>/dev/null || echo unknown)
      SIGNER=$(codesign -dvvv "$APPDIR" 2>&1 | awk -F= '/^Authority=/{print $2; exit}')
    fi
    # Hard-assert identity: polling ASC for BUILD_NUMBER while the IPA
    # carries a different build (injection miss) looks exactly like
    # "upload never landed". Widget version/build must match the app
    # or ASC rejects the delivery.
    if [ -n "$APPDIR" ]; then
      PB=/usr/libexec/PlistBuddy
      IPA_BUNDLE=$($PB -c 'Print :CFBundleIdentifier' "$APPDIR/Info.plist" 2>/dev/null || echo unknown)
      IPA_VER=$($PB -c 'Print :CFBundleShortVersionString' "$APPDIR/Info.plist" 2>/dev/null || echo unknown)
      IPA_BUILD=$($PB -c 'Print :CFBundleVersion' "$APPDIR/Info.plist" 2>/dev/null || echo unknown)
      echo "::notice::$scheme IPA bundle=$IPA_BUNDLE version=$IPA_VER build=$IPA_BUILD (expect com.liujie.muse.player / build $BUILD_NUMBER)"
      IPA_ENCRYPTION=$($PB -c 'Print :ITSAppUsesNonExemptEncryption' "$APPDIR/Info.plist" 2>/dev/null || echo MISSING)
      echo "::notice::$scheme IPA ITSAppUsesNonExemptEncryption=$IPA_ENCRYPTION (expect false)"
      if [ "$IPA_ENCRYPTION" != "false" ]; then
        echo "::error::$scheme IPA ITSAppUsesNonExemptEncryption=$IPA_ENCRYPTION; export compliance would block TestFlight, refusing to upload"
        return 1
      fi
      if [ "$IPA_BUNDLE" != "com.liujie.muse.player" ] || [ "$IPA_BUILD" != "$BUILD_NUMBER" ]; then
        echo "::error::$scheme IPA identity mismatch bundle=$IPA_BUNDLE build=$IPA_BUILD expected build $BUILD_NUMBER; refusing to upload"
        return 1
      fi
      for APPEX in "$APPDIR"/PlugIns/*.appex; do
        [ -d "$APPEX" ] || continue
        W_VER=$($PB -c 'Print :CFBundleShortVersionString' "$APPEX/Info.plist" 2>/dev/null || echo unknown)
        W_BUILD=$($PB -c 'Print :CFBundleVersion' "$APPEX/Info.plist" 2>/dev/null || echo unknown)
        W_BUNDLE=$($PB -c 'Print :CFBundleIdentifier' "$APPEX/Info.plist" 2>/dev/null || echo unknown)
        echo "$scheme appex bundle=$W_BUNDLE version=$W_VER build=$W_BUILD"
        if [ "$W_VER" != "$IPA_VER" ] || [ "$W_BUILD" != "$IPA_BUILD" ]; then
          echo "::error::$scheme widget $W_BUNDLE version/build $W_VER/$W_BUILD != app $IPA_VER/$IPA_BUILD; ASC would reject, refusing to upload"
          return 1
        fi
        if [ ! -f "$APPEX/embedded.mobileprovision" ]; then
          echo "::error::$scheme widget $W_BUNDLE has no embedded provisioning profile; refusing to upload"
          return 1
        fi
      done
    fi
    echo "::notice::$scheme SIGNING $2 signer=[$SIGNER] profile=[$PROFILE_NAME] beta-reports-active=$BETA"
    echo "- $scheme $2 signer=[$SIGNER] profile=[$PROFILE_NAME] beta-reports-active=$BETA" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
    if [ "$BETA" != "true" ]; then
      echo "::error::$scheme $2 IPA beta-reports-active=$BETA (expected true); refusing to upload an uninstallable build"
      return 1
    fi
    # Nested code must carry the distribution signature in the IPA
    # (run #22: nettle.framework unsigned -> validate 90035-style
    # rejection). Ad-hoc archive re-signing above only helps if export
    # replaced it; verify every framework/dylib/appex here and refuse
    # to upload otherwise, naming the offenders.
    if [ -n "$APPDIR" ]; then
      BAD_NESTED=""; NESTED_TOTAL=0
      while IFS= read -r -d '' nested; do
        NESTED_TOTAL=$((NESTED_TOTAL+1))
        NESTED_AUTH=$(codesign -dvvv "$nested" 2>&1 | awk -F= '/^Authority=/{print $2; exit}')
        case "$NESTED_AUTH" in
          *"Apple Distribution"*) ;;
          *) BAD_NESTED="$BAD_NESTED ${nested##*/}:[${NESTED_AUTH:-unsigned/adhoc}]" ;;
        esac
      done < <(find "$APPDIR" -depth \( -path '*/Frameworks/*.framework' -o -path '*/Frameworks/*.dylib' -o -name '*.appex' \) -print0 2>/dev/null)
      echo "::notice::$scheme nested code distribution-signed: $((NESTED_TOTAL)) checked, bad=[${BAD_NESTED:-none}]"
      if [ -n "$BAD_NESTED" ]; then
        echo "::error::$scheme $2 IPA nested code not distribution-signed:$BAD_NESTED; refusing to upload (export did not re-sign ad-hoc archive frameworks)"
        return 1
      fi
    fi
    echo "$IPA" > /tmp/current-ipa-path
  }
  altool_errors() { # $1=log ; print real error lines only. Success output
    # says "No errors uploading/validating" (contains 'errors'!) and Apple
    # warnings carry ITMS codes without rejecting the delivery; matching
    # either would fail a good upload (or block it at validate).
    grep -iE "ERROR:|ITMS-[0-9]+|error:" "$1" 2>/dev/null | grep -viE "no errors|warning" || true
  }
  upload_ipa() { # $1=ipa ; altool exit code alone is unreliable (false-green
    # runs #18/#21: exit 0 but build never appeared in ASC). Require an
    # explicit success phrase and fail on any ERROR/ITMS line.
    echo "=== Validating $1 via altool ($ALTOOL_TYPE) ==="
    set +e
    xcrun altool --validate-app -f "$1" -t "$ALTOOL_TYPE" \
        --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID" > "/tmp/$scheme-validate.log" 2>&1
    VAL_RC=$?
    set -e
    tail -20 "/tmp/$scheme-validate.log"
    if [ "$VAL_RC" -ne 0 ] || [ -n "$(altool_errors "/tmp/$scheme-validate.log")" ]; then
      altool_errors "/tmp/$scheme-validate.log" | tail -5 | while IFS= read -r line; do echo "::error::$scheme validate: $line"; done
      echo "::error::$scheme altool validation failed (rc=$VAL_RC); not uploading"
      return 1
    fi
    echo "::notice::$scheme altool validation passed"
    echo "=== Uploading $1 via altool ($ALTOOL_TYPE) ==="
    set +e
    xcrun altool --upload-app -f "$1" -t "$ALTOOL_TYPE" \
        --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID" > "/tmp/$scheme-upload.log" 2>&1
    ALTOOL_RC=$?
    set -e
    tail -20 "/tmp/$scheme-upload.log"
    if [ -n "$(altool_errors "/tmp/$scheme-upload.log")" ]; then
      altool_errors "/tmp/$scheme-upload.log" | tail -5 | while IFS= read -r line; do echo "::error::$scheme upload: $line"; done
      echo "::error::$scheme altool reported errors (rc=$ALTOOL_RC); upload NOT confirmed"
      return 1
    fi
    if [ "$ALTOOL_RC" -ne 0 ]; then
      echo "::error::$scheme altool exited $ALTOOL_RC; upload NOT confirmed"
      return 1
    fi
    if ! grep -qiE "No errors uploading|succeeded with no errors|UPLOAD SUCCEEDED|Successfully uploaded|upload succeeded" "/tmp/$scheme-upload.log"; then
      echo "::error::$scheme altool output has no success phrase; upload NOT confirmed (false-green guard)"
      return 1
    fi
    echo "::notice::$scheme UPLOAD confirmed by altool success phrase"
  }
  cat > /tmp/exportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>teamID</key><string>$TEAM_ID</string>
<key>signingStyle</key><string>automatic</string>
<key>uploadSymbols</key><false/>
<key>stripSwiftSymbols</key><true/>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
  echo "=== Exporting+uploading $scheme (cloud signing, destination=upload) ==="
  rm -rf "/tmp/$scheme-export"
  if xcodebuild -exportArchive -archivePath "/tmp/$scheme.xcarchive" \
    -exportPath "/tmp/$scheme-export" \
    -exportOptionsPlist /tmp/exportOptions.plist -allowProvisioningUpdates $AUTH > "/tmp/$scheme-export.log" 2>&1; then
    tail -20 "/tmp/$scheme-export.log"
    # Fail closed: exit 0 alone is not proof (false-green history).
    # Xcode direct upload prints an explicit success line; without it,
    # do not claim upload and do not fall through to manual fallback
    # (the build may already have landed; a second upload of the same
    # build number would be rejected as duplicate and muddy diagnosis).
    if grep -qiE "Upload succeeded|UPLOAD SUCCEEDED|Successfully uploaded|No errors uploading" "/tmp/$scheme-export.log"; then
      echo "::notice::$scheme SIGNING cloud destination=upload UPLOAD confirmed by xcodebuild success output"
      echo "$scheme uploaded with cloud signing (destination=upload)"
      continue
    fi
    echo "::error::$scheme xcodebuild export exited 0 but no upload-success phrase in log; upload NOT confirmed (false-green guard)"
    grep -iE "error:|ITMS|upload" "/tmp/$scheme-export.log" | grep -viE "dSYM|Upload Symbols" | tail -8 | while IFS= read -r line; do echo "::error::$scheme export: $line"; done
    exit 65
  fi
  tail -20 "/tmp/$scheme-export.log"
  # Only fall back to manual signing when cloud export failed at the
  # signing/provisioning stage (nothing uploaded). Any other failure
  # (validation/upload/ITMS) may mean the build already landed; stop
  # instead of re-uploading the same build number via altool.
  if grep -qiE "Upload succeeded|UPLOAD SUCCEEDED|Successfully uploaded" "/tmp/$scheme-export.log"; then
    echo "::error::$scheme export reported upload success but exited nonzero; not falling back (build may have landed)"
    exit 65
  fi
  if ! grep -qiE "provisioning|signing certificate|no certificate|entitlement" "/tmp/$scheme-export.log"; then
    echo "::error::$scheme cloud destination=upload export failed (not a signing-stage error); not falling back to manual/altool"
    grep -iE "error:|ITMS|validation|upload" "/tmp/$scheme-export.log" | grep -viE "dSYM|Upload Symbols" | tail -8 | while IFS= read -r line; do echo "::error::$scheme export: $line"; done
    exit 65
  fi
  echo "::warning::$scheme cloud-signed export failed at signing stage; falling back to manual signing"
  grep -iE "error:|ITMS|validation|provisioning|signing|entitlement" "/tmp/$scheme-export.log" | grep -viE "dSYM|Upload Symbols" | tail -8 | while IFS= read -r line; do echo "::warning::$scheme cloud export: $line"; done
  setup_manual_signing
  # Widget profile only exists/is needed for iOS; referencing it in a
  # tvOS-only manual export points at a profile that was never created.
  if [ "$scheme" = "Muse-tvOS" ]; then WIDGET_PROFILE_ENTRY=""; else WIDGET_PROFILE_ENTRY="<key>com.liujie.muse.player.widget</key><string>Muse One Widget App Store</string>"; fi
  cat > /tmp/exportOptions-manual.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>export</string>
<key>teamID</key><string>$TEAM_ID</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>$IDENTITY_HASH</string>
<key>provisioningProfiles</key><dict>
<key>com.liujie.muse.player</key><string>$APP_PROFILE_NAME</string>
$WIDGET_PROFILE_ENTRY
</dict>
<key>uploadSymbols</key><false/>
<key>stripSwiftSymbols</key><true/>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
  rm -rf "/tmp/$scheme-export-manual"
  if ! xcodebuild -exportArchive -archivePath "/tmp/$scheme.xcarchive" \
    -exportPath "/tmp/$scheme-export-manual" \
    -exportOptionsPlist /tmp/exportOptions-manual.plist $AUTH > "/tmp/$scheme-export-manual.log" 2>&1; then
    tail -100 "/tmp/$scheme-export-manual.log"
    grep -iE "error:|ITMS|validation|provisioning|signing|entitlement" "/tmp/$scheme-export-manual.log" | grep -viE "dSYM|Upload Symbols" | tail -8 | while IFS= read -r line; do echo "::error::$scheme manual export: $line"; done
    echo "::error::$scheme manual export tail: $(tail -3 "/tmp/$scheme-export-manual.log" | tr '\n' ' ')"
    exit 65
  fi
  tail -20 "/tmp/$scheme-export-manual.log"
  inspect_ipa "/tmp/$scheme-export-manual" "MANUAL-FALLBACK" || exit 65
  upload_ipa "$(cat /tmp/current-ipa-path)" || exit 65
  echo "::warning::$scheme uploaded with MANUAL signing fallback (cloud signing failed)"
done
# --- iOS Ad Hoc export (direct install, bypasses TestFlight invite) -------
# Runs AFTER the archive/TestFlight loop so manual Ad Hoc profiles/certs
# can never contaminate the cloud-signed TF export. Only when iOS was
# built; TF_ADHOC=0 disables it in testflight mode (adhoc mode always
# exports: it is the deliverable). Produces adhoc/MuseOne-<build>.ipa +
# manifest.plist
# (OTA) + install.html in the workspace (workflow uploads them as artifact),
# and, when GH_TOKEN is available (workflow permissions contents:write),
# publishes them to GitHub Release tag adhoc-<build> so the phone can
# install over the air via itms-services. Ad Hoc IPA only installs on
# devices whose UDID is registered in the developer account.
ADHOC_PUBLISHED=0
ADHOC_VERIFIED=0
if { [ "$RELEASE_MODE" = "adhoc" ] || [ "${TF_ADHOC:-1}" = "1" ]; } && [ -d /tmp/Muse-iOS.xcarchive ]; then
  echo "=== iOS Ad Hoc export (build $BUILD_NUMBER) ==="
  setup_manual_signing adhoc
  ADHOC_DIR="$PWD/adhoc"; rm -rf "$ADHOC_DIR"; mkdir -p "$ADHOC_DIR"
  ADHOC_OK=0
  for ADHOC_METHOD in release-testing ad-hoc; do
    cat > /tmp/exportOptions-adhoc.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>$ADHOC_METHOD</string>
<key>destination</key><string>export</string>
<key>teamID</key><string>$TEAM_ID</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>$IDENTITY_HASH</string>
<key>provisioningProfiles</key><dict>
<key>com.liujie.muse.player</key><string>$PROFILE_IOS</string>
<key>com.liujie.muse.player.widget</key><string>$PROFILE_WIDGET</string>
</dict>
<key>stripSwiftSymbols</key><true/>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
    rm -rf /tmp/Muse-iOS-export-adhoc
    if xcodebuild -exportArchive -archivePath /tmp/Muse-iOS.xcarchive \
      -exportPath /tmp/Muse-iOS-export-adhoc \
      -exportOptionsPlist /tmp/exportOptions-adhoc.plist $AUTH > /tmp/adhoc-export.log 2>&1; then
      ADHOC_OK=1; echo "Ad Hoc export method=$ADHOC_METHOD OK"; break
    fi
    echo "::warning::Ad Hoc export method=$ADHOC_METHOD failed, trying next"
    grep -iE "error:|provisioning|signing|entitlement|method" /tmp/adhoc-export.log | tail -5 | while IFS= read -r line; do echo "::warning::adhoc export: $line"; done
  done
  if [ "$ADHOC_OK" != "1" ]; then
    tail -50 /tmp/adhoc-export.log
    if [ "$RELEASE_MODE" = "adhoc" ]; then
      echo "::error::iOS Ad Hoc export failed in adhoc mode; no direct-install link this run"
    else
      echo "::error::iOS Ad Hoc export failed (TestFlight upload above already done)"
    fi
    exit 65
  fi
  ADHOC_IPA=$(find /tmp/Muse-iOS-export-adhoc -maxdepth 1 -name '*.ipa' | head -1)
  [ -n "$ADHOC_IPA" ] || { echo "::error::Ad Hoc export produced no IPA"; exit 65; }
  # Verify: identity, distribution signer, embedded profile lists devices.
  rm -rf /tmp/adhoc-inspect && mkdir -p /tmp/adhoc-inspect
  (cd /tmp/adhoc-inspect && unzip -q "$ADHOC_IPA") || { echo "::error::Ad Hoc IPA unzip failed"; exit 65; }
  ADHOC_APP=$(find /tmp/adhoc-inspect/Payload -maxdepth 1 -name '*.app' | head -1)
  PB=/usr/libexec/PlistBuddy
  A_BUNDLE=$($PB -c 'Print :CFBundleIdentifier' "$ADHOC_APP/Info.plist" 2>/dev/null || echo unknown)
  A_VER=$($PB -c 'Print :CFBundleShortVersionString' "$ADHOC_APP/Info.plist" 2>/dev/null || echo unknown)
  A_BUILD=$($PB -c 'Print :CFBundleVersion' "$ADHOC_APP/Info.plist" 2>/dev/null || echo unknown)
  A_SIGNER=$(codesign -dvvv "$ADHOC_APP" 2>&1 | awk -F= '/^Authority=/{print $2; exit}')
  A_DEVICES=0; A_PROFILE=unknown
  if [ -f "$ADHOC_APP/embedded.mobileprovision" ]; then
    security cms -D -i "$ADHOC_APP/embedded.mobileprovision" > /tmp/adhoc-emb.plist 2>/dev/null || true
    A_PROFILE=$($PB -c 'Print :Name' /tmp/adhoc-emb.plist 2>/dev/null || echo unknown)
    A_DEVICES=$($PB -c 'Print :ProvisionedDevices' /tmp/adhoc-emb.plist 2>/dev/null | grep -cE '^[[:space:]]+[A-Fa-f0-9-]{20,}' || true)
  fi
  echo "::notice::ADHOC IPA bundle=$A_BUNDLE version=$A_VER build=$A_BUILD signer=[$A_SIGNER] profile=[$A_PROFILE] provisionedDevices=$A_DEVICES"
  if [ "$A_BUNDLE" != "com.liujie.muse.player" ] || [ "$A_BUILD" != "$BUILD_NUMBER" ] || [ "$A_DEVICES" -lt 1 ]; then
    echo "::error::Ad Hoc IPA check failed bundle=$A_BUNDLE build=$A_BUILD devices=$A_DEVICES; refusing to publish"
    exit 65
  fi
  case "$A_SIGNER" in *"Apple Distribution"*|*"iPhone Distribution"*) ;; *) echo "::error::Ad Hoc signer not Distribution: [$A_SIGNER]"; exit 65;; esac
  cp "$ADHOC_IPA" "$ADHOC_DIR/MuseOne-$BUILD_NUMBER.ipa"
  # OTA manifest: IPA URL is the predictable GitHub Release asset URL.
  ADHOC_TAG="adhoc-$BUILD_NUMBER"
  ADHOC_BASE="https://github.com/${GITHUB_REPOSITORY:-mhbv8mh22m-ui/muse-player}/releases/download/$ADHOC_TAG"
  cat > "$ADHOC_DIR/manifest.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
<key>assets</key><array><dict>
<key>kind</key><string>software-package</string>
<key>url</key><string>$ADHOC_BASE/MuseOne-$BUILD_NUMBER.ipa</string>
</dict></array>
<key>metadata</key><dict>
<key>bundle-identifier</key><string>com.liujie.muse.player</string>
<key>bundle-version</key><string>$A_VER</string>
<key>kind</key><string>software</string>
<key>title</key><string>MuseOne Player</string>
</dict></dict></array></dict></plist>
PLIST
  ADHOC_INSTALL=$(python3 -c "import urllib.parse,sys;print('itms-services://?action=download-manifest&url='+urllib.parse.quote(sys.argv[1],safe=''))" "$ADHOC_BASE/manifest.plist")
  cat > "$ADHOC_DIR/install.html" <<HTML
<!DOCTYPE html><html lang="zh"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>MuseOne 直装</title></head><body style="font-family:-apple-system;text-align:center;padding:40px 20px">
<h2>MuseOne Player $A_VER ($BUILD_NUMBER)</h2>
<p><a href="$ADHOC_INSTALL" style="display:inline-block;background:#111;color:#fff;padding:16px 36px;border-radius:14px;text-decoration:none;font-size:20px">点此直装</a></p>
<p>仅已注册 UDID 的设备可装。装完到 设置→通用→VPN与设备管理 信任开发者。</p>
</body></html>
HTML
  echo "::notice::ADHOC files in adhoc/ size=$(stat -f%z "$ADHOC_DIR/MuseOne-$BUILD_NUMBER.ipa") sha256=$(shasum -a 256 "$ADHOC_DIR/MuseOne-$BUILD_NUMBER.ipa" | awk '{print $1}')"
  echo "- Ad Hoc IPA: adhoc/MuseOne-$BUILD_NUMBER.ipa (devices=$A_DEVICES)" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
  # --- Publish: GitHub Release (IPA + manifest) + backup manifest -------
  # Primary: Release tag adhoc-<build> holds IPA, manifest.plist and
  # install.html. Backup: manifest-<build>.plist (small text file only,
  # NEVER the IPA) committed to the adhoc branch via the contents API,
  # served redirect-free from raw.githubusercontent.com. OTA manifest
  # fetch is the fragile step (Release assets redirect to signed S3
  # URLs); the raw backup gives a second, independent manifest URL for
  # the same IPA. Backup failure only warns; it never fails the run.
  ADHOC_REPO="${GITHUB_REPOSITORY:-mhbv8mh22m-ui/muse-player}"
  ADHOC_IPA_URL="$ADHOC_BASE/MuseOne-$BUILD_NUMBER.ipa"
  ADHOC_MANIFEST_URL="$ADHOC_BASE/manifest.plist"
  ADHOC_BACKUP_MANIFEST_URL=""
  ADHOC_BACKUP_INSTALL=""
  ADHOC_PRIMARY_OK=0
  if [ -n "${GH_TOKEN:-}" ] && command -v gh >/dev/null; then
    if gh release view "$ADHOC_TAG" >/dev/null 2>&1 || gh release create "$ADHOC_TAG" --title "MuseOne Ad Hoc $A_VER ($BUILD_NUMBER)" --notes "Ad Hoc direct install build $BUILD_NUMBER. Registered devices only."; then
      if gh release upload "$ADHOC_TAG" "$ADHOC_DIR/MuseOne-$BUILD_NUMBER.ipa" "$ADHOC_DIR/manifest.plist" "$ADHOC_DIR/install.html" --clobber; then
        ADHOC_PRIMARY_OK=1
        echo "::notice::ADHOC published $ADHOC_IPA_URL"
        echo "::notice::ADHOC install link: $ADHOC_INSTALL"
        echo "- Ad Hoc install: $ADHOC_INSTALL" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
      else
        echo "::error::Ad Hoc GitHub Release upload failed (IPA still in adhoc/ artifact); trying backup manifest publish"
      fi
    else
      echo "::error::Ad Hoc GitHub Release create failed; workflow needs permissions contents:write + GH_TOKEN env (IPA still in adhoc/ artifact); trying backup manifest publish"
    fi
    # Backup manifest on the adhoc branch. Best-effort: every step is
    # checked explicitly and any failure returns 1 to a warning only.
    publish_backup_manifest() {
      _path="manifest-$BUILD_NUMBER.plist"
      if ! gh api "repos/$ADHOC_REPO/branches/adhoc" >/dev/null 2>&1; then
        _default=$(gh api "repos/$ADHOC_REPO" --jq .default_branch 2>/dev/null) || return 1
        [ -n "$_default" ] || return 1
        _sha=$(gh api "repos/$ADHOC_REPO/git/ref/heads/$_default" --jq .object.sha 2>/dev/null) || return 1
        [ -n "$_sha" ] || return 1
        gh api -X POST "repos/$ADHOC_REPO/git/refs" \
          -f ref="refs/heads/adhoc" -f sha="$_sha" >/dev/null 2>&1 || return 1
        echo "created adhoc branch from $_default for backup manifests"
      fi
      _existing_sha=$(gh api "repos/$ADHOC_REPO/contents/$_path?ref=adhoc" --jq .sha 2>/dev/null || true)
      _b64=$(base64 < "$ADHOC_DIR/manifest.plist" | tr -d '\n') || return 1
      if [ -n "$_existing_sha" ]; then
        gh api -X PUT "repos/$ADHOC_REPO/contents/$_path" \
          -f message="Ad Hoc manifest build $BUILD_NUMBER" \
          -f content="$_b64" -f branch="adhoc" -f sha="$_existing_sha" >/dev/null 2>&1 || return 1
      else
        gh api -X PUT "repos/$ADHOC_REPO/contents/$_path" \
          -f message="Ad Hoc manifest build $BUILD_NUMBER" \
          -f content="$_b64" -f branch="adhoc" >/dev/null 2>&1 || return 1
      fi
      return 0
    }
    if publish_backup_manifest; then
      ADHOC_BACKUP_MANIFEST_URL="https://raw.githubusercontent.com/$ADHOC_REPO/adhoc/manifest-$BUILD_NUMBER.plist"
      ADHOC_BACKUP_INSTALL=$(python3 -c "import urllib.parse,sys;print('itms-services://?action=download-manifest&url='+urllib.parse.quote(sys.argv[1],safe=''))" "$ADHOC_BACKUP_MANIFEST_URL")
      echo "::notice::ADHOC backup manifest published $ADHOC_BACKUP_MANIFEST_URL"
      echo "::notice::ADHOC backup install link: $ADHOC_BACKUP_INSTALL"
      echo "- Ad Hoc backup install: $ADHOC_BACKUP_INSTALL" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
    else
      echo "::warning::ADHOC backup manifest publish to adhoc branch failed; primary Release link above is unaffected"
    fi
  else
    echo "::warning::GH_TOKEN/gh unavailable: Ad Hoc IPA only in adhoc/ (workflow artifact); OTA link not published"
  fi
  if [ "$ADHOC_PRIMARY_OK" = "1" ] || [ -n "$ADHOC_BACKUP_MANIFEST_URL" ]; then
    ADHOC_PUBLISHED=1
  fi
  # --- Post-publish self-check ------------------------------------------
  # Follow redirects and prove: IPA URL answers 200/206, each published
  # manifest answers 200, parses as a plist, and carries the expected
  # bundle id + this build's IPA URL. Failure prints an error annotation
  # but never deletes the published links (they may still work on the
  # phone; a human decides). Retries cover CDN propagation lag.
  if [ "$ADHOC_PUBLISHED" = "1" ]; then
    if ADHOC_MANIFEST_URL="$ADHOC_MANIFEST_URL" \
       ADHOC_BACKUP_MANIFEST_URL="$ADHOC_BACKUP_MANIFEST_URL" \
       ADHOC_IPA_URL="$ADHOC_IPA_URL" ADHOC_PRIMARY_OK="$ADHOC_PRIMARY_OK" \
       python3 - <<'PYEOF'
import os, plistlib, sys, time, urllib.request, urllib.error
ipa_url = os.environ['ADHOC_IPA_URL']
manifests = []
if os.environ.get('ADHOC_PRIMARY_OK') == '1':
    manifests.append(('primary', os.environ['ADHOC_MANIFEST_URL']))
if os.environ.get('ADHOC_BACKUP_MANIFEST_URL'):
    manifests.append(('backup', os.environ['ADHOC_BACKUP_MANIFEST_URL']))
def fetch(url, headers=None):
    req = urllib.request.Request(url, headers=headers or {})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.status, r.read()
last = ''
for attempt in range(1, 4):
    try:
        # Range GET instead of HEAD: some signed-URL backends reject HEAD.
        status, _ = fetch(ipa_url, {'Range': 'bytes=0-0'})
        assert status in (200, 206), f'IPA HTTP {status}'
        verified, failed = [], []
        for label, url in manifests:
            try:
                status, body = fetch(url)
                assert status == 200, f'HTTP {status}'
                doc = plistlib.loads(body)
                item = doc['items'][0]
                bundle = item['metadata']['bundle-identifier']
                assert bundle == 'com.liujie.muse.player', f'bundle {bundle}'
                asset = item['assets'][0]['url']
                assert asset == ipa_url, f'asset url {asset}'
                verified.append(label)
                print(f'::notice::ADHOC verified {label} manifest={url} '
                      f'ipa={ipa_url} bundle={bundle} http=200')
            except Exception as e:
                failed.append(f'{label}: {e}')
        # One verified manifest + reachable IPA is a usable install
        # link; the other copy may just be CDN propagation lag (raw
        # branch content especially), so warn instead of failing.
        if verified:
            if failed:
                print('::warning::ADHOC self-check partial: '
                      + '; '.join(failed)
                      + ' (verified copy above is the one to use)')
            sys.exit(0)
        raise AssertionError('no manifest verified (' + '; '.join(failed) + ')')
    except Exception as e:
        last = str(e)
        print(f'ADHOC self-check attempt {attempt}/3 failed: {e}')
        if attempt < 3:
            time.sleep(10)
print(f'::error::ADHOC self-check FAILED after 3 attempts: {last} '
      '(published links left in place, NOT deleted; try the backup '
      'install link, and check the Release assets manually)')
sys.exit(1)
PYEOF
    then
      ADHOC_VERIFIED=1
    else
      ADHOC_VERIFIED=0
    fi
  fi
  # Nothing published at all is a hard failure (previous behaviour),
  # now reached only after the backup path also had its chance.
  if [ "$ADHOC_PUBLISHED" != "1" ] && [ -n "${GH_TOKEN:-}" ]; then
    echo "::error::Ad Hoc publish failed on both Release and adhoc-branch backup (IPA still in adhoc/ artifact)"
    exit 65
  fi
fi
# Ad Hoc mode, iOS only: nothing was uploaded to TestFlight, so the ASC
# group wait below has nothing to wait for and must not drag (or fail)
# the direct-install deliverable. The install link is the result; it
# must be published AND self-checked for this run to call itself done.
if [ "$RELEASE_MODE" = "adhoc" ] && [ "$RELEASE_PLATFORMS_RESOLVED" = "ios" ]; then
  if [ "$ADHOC_PUBLISHED" != "1" ]; then
    echo "::error::RELEASE mode=adhoc but no Ad Hoc install link was published (GH_TOKEN/gh missing?); IPA is in the adhoc/ workflow artifact only"
    exit 65
  fi
  if [ "$ADHOC_VERIFIED" != "1" ]; then
    echo "::error::RELEASE mode=adhoc: install link published but post-publish self-check failed (see ADHOC self-check error above); links left published for manual try"
    exit 65
  fi
  echo "::notice::RELEASE mode=adhoc (iOS only): skipping TestFlight/ASC group wait; Ad Hoc install link above is verified"
  echo "DONE - $PLATFORMS_LABEL Ad Hoc direct-install link published and verified (TestFlight skipped, ci/release-mode.txt)"
  exit 0
fi
if [ "$RELEASE_MODE" = "adhoc" ]; then
  # both-platform adhoc run: only tvOS went to TestFlight; do not wait
  # for an iOS ASC build that was never uploaded.
  PLATFORMS_CSV="TV_OS"; export PLATFORMS_CSV
  echo "::warning::RELEASE mode=adhoc with both platforms: iOS is Ad Hoc only, ASC wait below covers tvOS only"
fi
echo "ALL UPLOADED ($PLATFORMS_LABEL) - now adding build(s) to the internal TestFlight group automatically"
# --- Add the new builds to the internal test group via ASC API --------------
# Uploading alone does not make a build installable: it must belong to a
# TestFlight group, which used to be a manual App Store Connect step (and a
# build missing from the group shows as unavailable/removed in TestFlight).
# Here we, idempotently:
#   1. find the internal group (default name below, TF_INTERNAL_GROUP to
#      override; falls back to the only internal group if the name differs),
#   2. set hasAccessToAllBuilds so future builds are available automatically,
#   3. wait for this run's selected-platform build(s) to finish processing (VALID),
#      fixing export compliance if Apple still asks,
#   4. explicitly add the selected build(s) to the group (skipping ones already in).
python3 - <<'PYEOF'
import base64, json, os, subprocess, sys, time
import urllib.request, urllib.error, urllib.parse

API = "https://api.appstoreconnect.apple.com/v1"
BUNDLE_ID = "com.liujie.muse.player"
GROUP_NAME = os.environ.get("TF_INTERNAL_GROUP", "缪斯群")
BUILD_NUMBER = os.environ["BUILD_NUMBER"]
WAIT_MINUTES = int(os.environ.get("TF_WAIT_MINUTES", "45"))
# Only wait for / add the platform(s) this run actually uploaded
# (iOS-only run must not wait 45 min for a tvOS build that was never sent).
PLATFORMS = tuple(p for p in os.environ.get("PLATFORMS_CSV", "IOS,TV_OS").split(",") if p)
PLATFORMS_LABEL = os.environ.get("PLATFORMS_LABEL", "iOS + tvOS")
kid, iss = os.environ['ASC_KEY_ID'], os.environ['ASC_ISSUER_ID']
key_path = os.path.expanduser(f"~/.appstoreconnect/private_keys/AuthKey_{kid}.p8")

def b64(b): return base64.urlsafe_b64encode(b).rstrip(b'=').decode()
_jwt = [None, 0]
def jwt():
    if _jwt[0] and time.time() - _jwt[1] < 600:
        return _jwt[0]
    now = int(time.time())
    head = b64(json.dumps({"alg":"ES256","kid":kid,"typ":"JWT"}).encode())
    body = b64(json.dumps({"iss":iss,"iat":now,"exp":now+900,"aud":"appstoreconnect-v1"}).encode())
    der = subprocess.run(['openssl','dgst','-sha256','-sign',key_path],
                         input=f"{head}.{body}".encode(), capture_output=True, check=True).stdout
    i = 2
    def read_int(d, i):
        ln = d[i+1]
        return d[i+2:i+2+ln].lstrip(b'\x00').rjust(32, b'\x00'), i+2+ln
    r, i = read_int(der, i); s, i = read_int(der, i)
    _jwt[0], _jwt[1] = f"{head}.{body}.{b64(r+s)}", now
    return _jwt[0]

class ASCError(Exception):
    def __init__(self, code, detail): super().__init__(f"HTTP {code}: {detail}"); self.code = code

def api(method, path, payload=None):
    last = None
    for attempt in range(3):
        req = urllib.request.Request(API + path, method=method,
            data=json.dumps(payload).encode() if payload is not None else None,
            headers={"Authorization": f"Bearer {jwt()}", "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=60) as resp:
                raw = resp.read()
                return resp.status, json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            last = ASCError(e.code, e.read().decode(errors='replace')[:600])
            if e.code not in (429, 500, 502, 503, 504):
                raise last
        except urllib.error.URLError as e:
            last = ASCError(0, str(e))
        time.sleep(10 * (attempt + 1))
    raise last

def get_all(path):
    out, included, url = [], [], path
    while url:
        _, data = api('GET', url)
        out += data.get('data', []) if isinstance(data.get('data'), list) else []
        included += data.get('included', [])
        nxt = (data.get('links') or {}).get('next')
        url = nxt[len(API):] if nxt and nxt.startswith(API) else None
    return out, included

def fail(msg):
    print(f"::error::{msg}")
    print("::error::Builds were uploaded; add them manually in App Store Connect > "
          f"Muse One > TestFlight > internal group '{GROUP_NAME}' > add build {BUILD_NUMBER}.")
    sys.exit(1)

try:
    apps, _ = get_all('/apps?filter[bundleId]=' + urllib.parse.quote(BUNDLE_ID))
    if not apps:
        fail(f"app {BUNDLE_ID} not found via ASC API")
    app_id = apps[0]['id']

    groups, _ = get_all(f'/betaGroups?filter[app]={app_id}&limit=200')
    internal = [g for g in groups if g['attributes'].get('isInternalGroup')]
    group = next((g for g in internal if g['attributes'].get('name') == GROUP_NAME), None) \
        or next((g for g in groups if g['attributes'].get('name') == GROUP_NAME), None) \
        or (internal[0] if len(internal) == 1 else None)
    if group is None:
        # New app record has no groups yet: create internal group with
        # access to all builds, then add the account holder as tester.
        _, created = api('POST', '/betaGroups', {'data': {
            'type': 'betaGroups',
            'attributes': {'name': GROUP_NAME, 'isInternalGroup': True,
                           'hasAccessToAllBuilds': True},
            'relationships': {'app': {'data': {'type': 'apps', 'id': app_id}}}}})
        group = created['data']; groups.append(group); internal.append(group)
        print(f"::notice::created internal TestFlight group '{GROUP_NAME}'")
        tester_email = os.environ.get('TF_TESTER_EMAIL', 'liu12jie345@icloud.com')
        try:
            existing, _ = get_all('/betaTesters?filter[email]=' +
                                  urllib.parse.quote(tester_email) + '&limit=200')
            # betaTesters are app-scoped via groups; only reuse if linked to this app is unknown, try add, fallback create
            added=False
            for t in existing:
                try:
                    api('POST', f"/betaGroups/{group['id']}/relationships/betaTesters",
                        {'data': [{'type': 'betaTesters', 'id': t['id']}]})
                    added=True; print(f"::notice::tester {tester_email} added to '{GROUP_NAME}'"); break
                except ASCError:
                    pass
            if not added:
                api('POST', '/betaTesters', {'data': {
                    'type': 'betaTesters',
                    'attributes': {'email': tester_email, 'firstName': '刘', 'lastName': '杰'},
                    'relationships': {'betaGroups': {'data': [
                        {'type': 'betaGroups', 'id': group['id']}]}}}})
                print(f"::notice::tester {tester_email} created in '{GROUP_NAME}'")
        except ASCError as e:
            print(f"::warning::could not add tester {tester_email}: {e}")
    group_id, group_name = group['id'], group['attributes'].get('name')
    print(f"internal TestFlight group: {group_name} ({group_id})")
    # Diagnostics + robustness: a tester may sit in a different internal
    # group than the named one (build then shows in TestFlight but install
    # fails 'app not available'). Log every group/tester state and add the
    # builds to ALL internal groups below.
    target_groups = internal if internal else [group]
    for g in groups:
        ga = g['attributes']
        try:
            testers, _ = get_all(f"/betaGroups/{g['id']}/betaTesters?limit=200")
            tinfo = ', '.join(
                f"{t['attributes'].get('email','?')}:{t['attributes'].get('state','?')}"
                for t in testers) or 'no testers'
        except ASCError as e:
            tinfo = f'tester list failed {e.code}'
        print(f"group '{ga.get('name')}' internal={ga.get('isInternalGroup')} "
              f"autoAll={ga.get('hasAccessToAllBuilds')} testers=[{tinfo}]")

    # Future builds available to the group automatically (internal groups only).
    auto_groups = set()
    for g in target_groups:
        if g['attributes'].get('hasAccessToAllBuilds'):
            auto_groups.add(g['id'])
            continue
        if not g['attributes'].get('isInternalGroup'):
            continue
        try:
            api('PATCH', f"/betaGroups/{g['id']}", {'data': {
                'type': 'betaGroups', 'id': g['id'],
                'attributes': {'hasAccessToAllBuilds': True}}})
            auto_groups.add(g['id'])
            print(f"hasAccessToAllBuilds enabled for '{g['attributes'].get('name')}'")
        except ASCError as e:
            print(f"::warning::could not enable hasAccessToAllBuilds for "
                  f"'{g['attributes'].get('name')}': {e}")

    # Wait for this run's builds (same build number, selected platforms) to process.
    deadline = time.time() + WAIT_MINUTES * 60
    builds, last_states, started = {}, None, time.time()
    while True:
        items, included = get_all(
            f'/builds?filter[app]={app_id}&filter[version]={BUILD_NUMBER}'
            '&include=preReleaseVersion,buildBetaDetail&limit=200')
        prv = {x['id']: x['attributes'] for x in included if x['type'] == 'preReleaseVersions'}
        beta = {x['id']: x['attributes'] for x in included if x['type'] == 'buildBetaDetails'}
        builds = {}
        for b in items:
            rel = (b.get('relationships') or {})
            prv_id = ((rel.get('preReleaseVersion') or {}).get('data') or {}).get('id')
            platform = (prv.get(prv_id) or {}).get('platform')
            if platform in PLATFORMS:
                beta_id = ((rel.get('buildBetaDetail') or {}).get('data') or {}).get('id')
                builds[platform] = {'id': b['id'],
                                    'state': b['attributes'].get('processingState'),
                                    'beta_id': beta_id,
                                    'beta': beta.get(beta_id) or {}}
        states = {p: builds.get(p, {}).get('state', 'NOT_SEEN_YET') for p in PLATFORMS}
        if states != last_states:
            print(f"::notice::build {BUILD_NUMBER} ASC state: " +
                  ', '.join(f"{p}={states[p]}" for p in PLATFORMS) +
                  f" ({int(time.time()-started)}s elapsed)")
            last_states = states
        bad = [p for p in PLATFORMS if states[p] in ('FAILED', 'INVALID')]
        if bad:
            fail(f"build {BUILD_NUMBER} processing failed for {', '.join(bad)}; see App Store Connect")
        if all(states[p] == 'VALID' for p in PLATFORMS):
            break
        if time.time() >= deadline:
            # False-green guard: timeout is failure, never warning-exit-0.
            # NOT_SEEN_YET means ASC never saw the build (upload did not
            # land); PROCESSING means it landed but is slow. Both fail so
            # a green run always means VALID + in group.
            never = [p for p in PLATFORMS if states[p] == 'NOT_SEEN_YET']
            if never:
                fail(f"build {BUILD_NUMBER} NEVER appeared in App Store Connect "
                     f"after {WAIT_MINUTES} min for {', '.join(never)} ({states}); "
                     "upload did not land - check Apple delivery email")
            fail(f"build {BUILD_NUMBER} still processing after {WAIT_MINUTES} min ({states})")
        time.sleep(60)

    for platform in PLATFORMS:
        b = builds[platform]
        print(f"::notice::{platform} build {BUILD_NUMBER} state={b['state']} "
              f"internal={b['beta'].get('internalBuildState')} "
              f"external={b['beta'].get('externalBuildState')} "
              f"autoNotify={b['beta'].get('autoNotifyEnabled')} "
              f"nonExemptEncryption={b['beta'].get('usesNonExemptEncryption')}")
    # Export compliance: only PATCH when Apple actually says it is
    # missing. Build 411 died here with HTTP 409: Info.plist already
    # declares ITSAppUsesNonExemptEncryption=false, so usesNonExemptEncryption
    # can read None while internal state is fine, and ASC rejects a
    # redundant PATCH with 409. That fatal exit also skipped group/tester/
    # internal-state diagnostics. Now: patch only on
    # MISSING_EXPORT_COMPLIANCE, treat 409 as "already answered" after a
    # re-fetch, and never abort here - the internal-ready gate below is
    # the hard check that compliance truly cleared.
    def asc_error_summary(e):
        try:
            errs = json.loads(str(e).split(': ', 1)[1]).get('errors') or []
            return '; '.join(
                f"{x.get('code','?')} {x.get('title','')} {x.get('detail','')}".strip()
                for x in errs) or str(e)[:300]
        except Exception:
            return ' '.join(str(e).split())[:300]
    def refresh_beta(platform):
        items, included = get_all(
            f'/builds?filter[app]={app_id}&filter[version]={BUILD_NUMBER}'
            '&include=preReleaseVersion,buildBetaDetail&limit=200')
        prv = {x['id']: x['attributes'] for x in included if x['type'] == 'preReleaseVersions'}
        beta = {x['id']: x['attributes'] for x in included if x['type'] == 'buildBetaDetails'}
        for b in items:
            rel = (b.get('relationships') or {})
            pid = ((rel.get('preReleaseVersion') or {}).get('data') or {}).get('id')
            if (prv.get(pid) or {}).get('platform') == platform:
                bid = ((rel.get('buildBetaDetail') or {}).get('data') or {}).get('id')
                return bid, beta.get(bid) or {}
        return None, {}
    def answer_compliance(platform, beta_id, beta_attrs):
        if beta_attrs.get('internalBuildState') != 'MISSING_EXPORT_COMPLIANCE':
            print(f"::notice::{platform} export compliance not missing "
                  f"(internal={beta_attrs.get('internalBuildState')} "
                  f"nonExemptEncryption={beta_attrs.get('usesNonExemptEncryption')}); no PATCH")
            return
        if not beta_id:
            print(f"::warning::{platform} MISSING_EXPORT_COMPLIANCE but no buildBetaDetail id")
            return
        for attempt in range(3):
            try:
                api('PATCH', f"/buildBetaDetails/{beta_id}", {'data': {
                    'type': 'buildBetaDetails', 'id': beta_id,
                    'attributes': {'usesNonExemptEncryption': False}}})
                print(f"::notice::{platform} export compliance answered (no non-exempt encryption)")
                return
            except ASCError as e:
                _, fresh = refresh_beta(platform)
                if fresh.get('internalBuildState') != 'MISSING_EXPORT_COMPLIANCE':
                    print(f"::notice::{platform} compliance PATCH {e.code} but state now "
                          f"internal={fresh.get('internalBuildState')} "
                          f"nonExemptEncryption={fresh.get('usesNonExemptEncryption')}; already answered")
                    return
                print(f"::warning::{platform} compliance PATCH attempt {attempt+1} "
                      f"HTTP {e.code}: {asc_error_summary(e)}")
                time.sleep(30)
        print(f"::warning::{platform} export compliance still missing after PATCH retries; "
              "internal-ready gate below will fail with the exact state")
    for platform in PLATFORMS:
        answer_compliance(platform, builds[platform]['beta_id'], builds[platform]['beta'])

    # Explicitly add the selected build(s) to every internal group (idempotent).
    # Run #25 / build 351: POST relationships/builds to a group with
    # hasAccessToAllBuilds returns HTTP 404 (ASC refuses manual adds to
    # auto-access groups; the build is already covered). Treating that as
    # fatal killed the run before the internal-state check below, so we
    # never learned whether 351 was READY_FOR_BETA_TESTING. Skip the POST
    # for auto-access groups, and forgive 404/409/422 there as covered.
    for g in target_groups:
        gid, gname = g['id'], g['attributes'].get('name')
        existing, _ = get_all(f'/betaGroups/{gid}/relationships/builds?limit=200')
        existing_ids = {x['id'] for x in existing}
        for platform in PLATFORMS:
            bid = builds[platform]['id']
            if bid in existing_ids:
                print(f"{platform} build {BUILD_NUMBER} already in group '{gname}'")
                continue
            if gid in auto_groups:
                print(f"::notice::{platform} build {BUILD_NUMBER} covered by auto-access group '{gname}' (no manual add)")
                continue
            try:
                api('POST', f'/betaGroups/{gid}/relationships/builds',
                    {'data': [{'type': 'builds', 'id': bid}]})
                print(f"{platform} build {BUILD_NUMBER} added to group '{gname}'")
            except ASCError as e:
                # 404/409/422 can mean auto-access already covers it; verify.
                existing, _ = get_all(f'/betaGroups/{gid}/relationships/builds?limit=200')
                if bid in {x['id'] for x in existing}:
                    print(f"{platform} build {BUILD_NUMBER} confirmed in group '{gname}'")
                elif gid in auto_groups and e.code in (404, 409, 422):
                    print(f"::notice::{platform} add to '{gname}' {e.code} (auto-access already covers build {BUILD_NUMBER})")
                else:
                    fail(f"{platform} build {BUILD_NUMBER} could not be added to '{gname}': {e}")
    # Tester-binding diagnostic (build 351 in group but TestFlight said
    # 'app not available'): a build is installable only for testers whose
    # state is ACCEPTED/INSTALLED in a group covering it, signed into
    # TestFlight with that same Apple Account. Surface every target-group
    # tester's state as one annotation so the next run proves/disproves
    # the binding instead of guessing.
    tester_states = []
    for g in target_groups:
        try:
            testers, _ = get_all(f"/betaGroups/{g['id']}/betaTesters?limit=200")
            for t in testers:
                tester_states.append(
                    f"{g['attributes'].get('name')}:{t['attributes'].get('email','?')}"
                    f"={t['attributes'].get('state','?')}")
        except ASCError as e:
            tester_states.append(f"{g['attributes'].get('name')}:list-failed-{e.code}")
    print(f"::notice::build {BUILD_NUMBER} tester states: {'; '.join(tester_states) or 'none'}")
    if tester_states and not any(s.rsplit('=', 1)[-1] in ('ACCEPTED', 'INSTALLED')
                                 for s in tester_states if '=' in s):
        print("::warning::no ACCEPTED/INSTALLED tester in any internal group; "
              "TestFlight will say 'app not available' until the invite is "
              "accepted with the tester Apple Account")
    # Green must mean installable, not just VALID+in-group: re-check the
    # internal beta state after compliance/group steps.
    for _try in range(10):
        items, included = get_all(
            f'/builds?filter[app]={app_id}&filter[version]={BUILD_NUMBER}'
            '&include=preReleaseVersion,buildBetaDetail&limit=200')
        prv2 = {x['id']: x['attributes'] for x in included if x['type'] == 'preReleaseVersions'}
        beta2 = {x['id']: x['attributes'] for x in included if x['type'] == 'buildBetaDetails'}
        ready = {}
        for b in items:
            rel = (b.get('relationships') or {})
            pid = ((rel.get('preReleaseVersion') or {}).get('data') or {}).get('id')
            plat = (prv2.get(pid) or {}).get('platform')
            if plat in PLATFORMS:
                bid2 = ((rel.get('buildBetaDetail') or {}).get('data') or {}).get('id')
                ready[plat] = (beta2.get(bid2) or {}).get('internalBuildState')
        if all(ready.get(p) in ('READY_FOR_BETA_TESTING', 'IN_BETA_TESTING') for p in PLATFORMS):
            break
        print(f"::notice::build {BUILD_NUMBER} internal beta state not ready yet: {ready}")
        for p in PLATFORMS:
            if ready.get(p) == 'MISSING_EXPORT_COMPLIANCE':
                bid3, attrs3 = refresh_beta(p)
                answer_compliance(p, bid3, attrs3)
        time.sleep(60)
    else:
        fail(f"build {BUILD_NUMBER} VALID and in group but internal state "
             f"not ready for testing: {ready}")
    print(f"::notice::build {BUILD_NUMBER} internal state ready: {ready}")
    # --- External beta + public link via ASC API ----------------------------
    # The ASC web UI kept failing external submission with a generic
    # "error processing your request" and the internal invite email never
    # arrived, so do the whole external path through the API instead:
    #   1. reuse/create an external beta group, enable its public link
    #      (small tester cap by default; TF_PUBLIC_LINK_LIMIT to change),
    #   2. fill beta app localizations (description/feedback email/
    #      privacyPolicyUrl, defaulting to docs/privacy.html in this
    #      public repo; TF_PRIVACY_POLICY_URL overrides) - a missing
    #      description or privacy URL blocks beta review submission,
    #   3. set demoAccountRequired=false + review notes on the per-app
    #      betaAppReviewDetail (contact fields only from env, never
    #      hardcoded; existing values are left alone),
    #   4. add this run's build(s) to the external group + whatsNew,
    #   5. POST /betaAppReviewSubmissions per build (idempotent: skip if
    #      a submission already exists).
    # External install still requires Beta App Review approval; the
    # public link exists before approval but testers cannot install
    # until the build is APPROVED. Failures here warn with Apple's exact
    # error (the web UI hides it) and do not undo the internal release.
    # TF_EXTERNAL=0 disables. The full public link is NOT printed: this
    # repo is public and Actions annotations are world-readable; copy
    # the link from ASC > TestFlight > external group instead.
    if os.environ.get('TF_EXTERNAL', '0') == '1':
        try:
            ext_name = os.environ.get('TF_EXTERNAL_GROUP', '刘杰')
            try:
                link_limit = max(1, min(10000, int(os.environ.get('TF_PUBLIC_LINK_LIMIT', '10'))))
            except ValueError:
                link_limit = 10
            fresh_groups, _ = get_all(f'/betaGroups?filter[app]={app_id}&limit=200')
            external = [g for g in fresh_groups if not g['attributes'].get('isInternalGroup')]
            ext = next((g for g in external if g['attributes'].get('name') == ext_name), None) \
                or (external[0] if external else None)
            if ext is None:
                _, created = api('POST', '/betaGroups', {'data': {
                    'type': 'betaGroups',
                    'attributes': {'name': ext_name, 'isInternalGroup': False,
                                   'publicLinkEnabled': True,
                                   'publicLinkLimitEnabled': True,
                                   'publicLinkLimit': link_limit},
                    'relationships': {'app': {'data': {'type': 'apps', 'id': app_id}}}}})
                ext = created['data']
                print(f"::notice::created external TestFlight group '{ext_name}'")
            ext_id, ext_label = ext['id'], ext['attributes'].get('name')
            api('PATCH', f"/betaGroups/{ext_id}", {'data': {
                'type': 'betaGroups', 'id': ext_id,
                'attributes': {'publicLinkEnabled': True,
                               'publicLinkLimitEnabled': True,
                               'publicLinkLimit': link_limit}}})
            _, ext_now = api('GET', f'/betaGroups/{ext_id}')
            ext_attrs = (ext_now.get('data') or {}).get('attributes') or {}
            print(f"::notice::external group '{ext_label}' publicLinkEnabled="
                  f"{ext_attrs.get('publicLinkEnabled')} limit={ext_attrs.get('publicLinkLimit')} "
                  f"link={'set (copy from ASC)' if ext_attrs.get('publicLink') else 'NOT SET'}")
            # Beta app localizations: description on EVERY locale is a
            # beta-review prerequisite; feedback email likewise required.
            locs, _ = get_all(f'/apps/{app_id}/betaAppLocalizations?limit=200')
            if not locs:
                print("::warning::no betaAppLocalizations found; beta review "
                      "submission will likely be rejected by Apple")
            for loc in locs:
                la = loc['attributes']
                patch_attrs = {}
                if not (la.get('description') or '').strip():
                    patch_attrs['description'] = os.environ.get(
                        'TF_BETA_DESCRIPTION', '个人媒体播放器测试。')
                if not (la.get('feedbackEmail') or '').strip():
                    patch_attrs['feedbackEmail'] = os.environ.get(
                        'TF_TESTER_EMAIL', 'liu12jie345@icloud.com')
                # Default: the privacy page shipped in this (public) repo;
                # TF_PRIVACY_POLICY_URL overrides. A missing privacy URL is
                # a likely cause of the ASC web UI's generic external-
                # submission error, so never leave it empty.
                privacy_url = os.environ.get(
                    'TF_PRIVACY_POLICY_URL',
                    'https://raw.githubusercontent.com/mhbv8mh22m-ui/'
                    'muse-player/main/docs/privacy.html').strip()
                if privacy_url and not (la.get('privacyPolicyUrl') or '').strip():
                    patch_attrs['privacyPolicyUrl'] = privacy_url
                if patch_attrs:
                    api('PATCH', f"/betaAppLocalizations/{loc['id']}", {'data': {
                        'type': 'betaAppLocalizations', 'id': loc['id'],
                        'attributes': patch_attrs}})
                    print(f"::notice::betaAppLocalization {la.get('locale')} "
                          f"filled {sorted(patch_attrs)}")
            # Per-app beta review detail (contact/demo/notes).
            try:
                _, detail_resp = api('GET', f'/apps/{app_id}/betaAppReviewDetail')
                detail = detail_resp.get('data') or {}
                if detail.get('id'):
                    da = detail.get('attributes') or {}
                    missing = [k for k in ('contactFirstName', 'contactLastName',
                                           'contactPhone', 'contactEmail')
                               if not (da.get(k) or '').strip()]
                    if missing:
                        print(f"::warning::betaAppReviewDetail missing {missing}; "
                              "fill in ASC Test Information or via TF_REVIEW_* env")
                    detail_patch = {'demoAccountRequired': False}
                    if not (da.get('notes') or '').strip():
                        detail_patch['notes'] = os.environ.get(
                            'TF_REVIEW_NOTES',
                            '无需登录。个人媒体播放器，用户自行导入订阅源；应用不提供媒体内容。')
                    for env_key, attr in (('TF_REVIEW_FIRST_NAME', 'contactFirstName'),
                                          ('TF_REVIEW_LAST_NAME', 'contactLastName'),
                                          ('TF_REVIEW_PHONE', 'contactPhone'),
                                          ('TF_REVIEW_EMAIL', 'contactEmail')):
                        if os.environ.get(env_key, '').strip():
                            detail_patch[attr] = os.environ[env_key].strip()
                    api('PATCH', f"/betaAppReviewDetails/{detail['id']}", {'data': {
                        'type': 'betaAppReviewDetails', 'id': detail['id'],
                        'attributes': detail_patch}})
                    print(f"::notice::betaAppReviewDetail updated {sorted(detail_patch)}")
            except ASCError as e:
                print(f"::warning::betaAppReviewDetail step failed HTTP {e.code}: "
                      f"{asc_error_summary(e)}")
            # Add builds to external group, whatsNew, submit for beta review.
            ext_existing, _ = get_all(f'/betaGroups/{ext_id}/relationships/builds?limit=200')
            ext_existing_ids = {x['id'] for x in ext_existing}
            review_states = {}
            for platform in PLATFORMS:
                bid = builds[platform]['id']
                if bid not in ext_existing_ids:
                    api('POST', f'/betaGroups/{ext_id}/relationships/builds',
                        {'data': [{'type': 'builds', 'id': bid}]})
                    print(f"::notice::{platform} build {BUILD_NUMBER} added to "
                          f"external group '{ext_label}'")
                try:
                    bloc, _ = get_all(f'/builds/{bid}/betaBuildLocalizations?limit=200')
                    zh = next((x for x in bloc
                               if x['attributes'].get('locale') == 'zh-Hans'), None)
                    whats_new = os.environ.get('TF_WHATS_NEW', '测试播放功能')
                    if zh is None:
                        api('POST', '/betaBuildLocalizations', {'data': {
                            'type': 'betaBuildLocalizations',
                            'attributes': {'locale': 'zh-Hans', 'whatsNew': whats_new},
                            'relationships': {'build': {'data': {
                                'type': 'builds', 'id': bid}}}}})
                    elif not (zh['attributes'].get('whatsNew') or '').strip():
                        api('PATCH', f"/betaBuildLocalizations/{zh['id']}", {'data': {
                            'type': 'betaBuildLocalizations', 'id': zh['id'],
                            'attributes': {'whatsNew': whats_new}}})
                except ASCError as e:
                    print(f"::warning::{platform} whatsNew step failed HTTP {e.code}: "
                          f"{asc_error_summary(e)}")
                submission = None
                try:
                    _, sub_resp = api('GET', f'/builds/{bid}/betaAppReviewSubmission')
                    submission = sub_resp.get('data')
                except ASCError as e:
                    if e.code != 404:
                        print(f"::warning::{platform} beta review lookup HTTP {e.code}: "
                              f"{asc_error_summary(e)}")
                if submission:
                    review_states[platform] = (submission.get('attributes') or {}).get(
                        'betaReviewState', 'EXISTS')
                    print(f"::notice::{platform} build {BUILD_NUMBER} beta review "
                          f"already submitted: {review_states[platform]}")
                else:
                    try:
                        _, sub_created = api('POST', '/betaAppReviewSubmissions', {'data': {
                            'type': 'betaAppReviewSubmissions',
                            'relationships': {'build': {'data': {
                                'type': 'builds', 'id': bid}}}}})
                        review_states[platform] = ((sub_created.get('data') or {})
                            .get('attributes') or {}).get('betaReviewState', 'SUBMITTED')
                        print(f"::notice::{platform} build {BUILD_NUMBER} submitted "
                              f"for Beta App Review: {review_states[platform]}")
                    except ASCError as e:
                        review_states[platform] = f'SUBMIT_FAILED_{e.code}'
                        print(f"::warning::{platform} beta review submission failed "
                              f"HTTP {e.code}: {asc_error_summary(e)}")
            print(f"::notice::EXTERNAL build {BUILD_NUMBER} group='{ext_label}' "
                  f"publicLinkEnabled={ext_attrs.get('publicLinkEnabled')} "
                  f"review={review_states} - external install only after "
                  "Beta App Review APPROVED; copy public link from ASC")
        except ASCError as e:
            print(f"::warning::external beta/public-link step failed HTTP {e.code}: "
                  f"{asc_error_summary(e)} (internal release unaffected)")
    print(f"::notice::build {BUILD_NUMBER} ({PLATFORMS_LABEL}) is in internal group '{group_name}' - "
          "install/update from TestFlight, no manual step needed")
except ASCError as e:
    fail(f"adding build {BUILD_NUMBER} to internal group failed: {e}")
PYEOF
echo "DONE - $PLATFORMS_LABEL uploaded and added to the internal TestFlight group"
