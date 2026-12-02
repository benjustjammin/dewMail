#!/bin/zsh
# Publishes the Mac download: archives DewMail-macOS (with Sparkle), has Apple sign it with the team's cloud-managed
# Developer ID and notarise it, packs DewMail.dmg, signs it for Sparkle, adds it to docs/appcast.xml (the update feed
# every installed copy checks daily) and creates the GitHub release. Bump CURRENT_PROJECT_VERSION in project.yml and
# commit first; push the appcast commit afterwards (the script says when).
#
#   Tools/release-mac.sh "One or two lines on what's new."
#
# Needs: gh (signed in), Xcode signed in to the team, and the Sparkle signing key in the login Keychain (account
# "dewmail", made with Sparkle's generate_keys; its public half is SUPublicEDKey in project.yml).
set -euo pipefail
cd "${0:A:h}/.."
NOTES=${1:?usage: Tools/release-mac.sh "release notes"}
REPO=benjustjammin/dewMail
SPARKLE=2.10.1
TOOLS=~/Library/Caches/dew-sparkle-$SPARKLE
WORK=$(mktemp -d /tmp/dewmail-release.XXXX)
# Tidy up afterwards: the temporary copies would otherwise stay registered with macOS, and notifications can pick up
# a stale one's icon.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
cleanup() { find $WORK -name "*.app" -maxdepth 6 -type d -exec $LSREGISTER -u {} \; 2>/dev/null; rm -rf $WORK; }
trap cleanup EXIT

if [[ ! -x $TOOLS/bin/sign_update ]]; then
  mkdir -p $TOOLS && gh release download $SPARKLE --repo sparkle-project/Sparkle --pattern "Sparkle-$SPARKLE.tar.xz" --dir $TOOLS
  tar -xf $TOOLS/Sparkle-$SPARKLE.tar.xz -C $TOOLS bin
fi

xcodegen generate >/dev/null
# Xcode's archive cache sometimes goes bad between releases ("accessing build database … disk I/O error"); start clean.
rm -rf ~/Library/Developer/Xcode/DerivedData/DewMail-*/Build/Intermediates.noindex/ArchiveIntermediates(N)   # (N): fine if there's none
xcodebuild archive -project DewMail.xcodeproj -scheme DewMail-macOS -configuration Release \
  -archivePath $WORK/DewMail.xcarchive -allowProvisioningUpdates -quiet
APP="$WORK/DewMail.xcarchive/Products/Applications/Dew Mail.app"
BUILD=$(defaults read "$APP/Contents/Info.plist" CFBundleVersion)
VERSION=$(defaults read "$APP/Contents/Info.plist" CFBundleShortVersionString)
TAG=v$VERSION-$BUILD
if gh release view $TAG --repo $REPO >/dev/null 2>&1; then echo "$TAG already exists: bump the build first"; exit 1; fi

cat > $WORK/ExportOptions.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string><key>destination</key><string>upload</string>
  <key>signingStyle</key><string>automatic</string><key>teamID</key><string>UTJ8CD785K</string>
</dict></plist>
EOF
echo "Uploading $VERSION ($BUILD) to Apple for notarisation…"
xcodebuild -exportArchive -archivePath $WORK/DewMail.xcarchive -exportOptionsPlist $WORK/ExportOptions.plist \
  -exportPath $WORK/export -allowProvisioningUpdates >/dev/null
until xcodebuild -exportNotarizedApp -archivePath $WORK/DewMail.xcarchive -exportPath $WORK/notarized >/dev/null 2>&1; do sleep 20; done
spctl -a -t exec "$WORK/notarized/Dew Mail.app" && xcrun stapler validate "$WORK/notarized/Dew Mail.app" >/dev/null

mkdir $WORK/dmg && ditto "$WORK/notarized/Dew Mail.app" "$WORK/dmg/Dew Mail.app" && ln -s /Applications $WORK/dmg/Applications
hdiutil create -volname "Dew Mail" -srcfolder $WORK/dmg -format UDZO -quiet $WORK/DewMail.dmg
SIGNATURE=$($TOOLS/bin/sign_update --account dewmail $WORK/DewMail.dmg)

# Newest first; Sparkle offers the newest item this Mac can run.
python3 - "$BUILD" "$VERSION" "$TAG" "$SIGNATURE" "$NOTES" <<'EOF'
import sys, html, email.utils, os
build, version, tag, signature, notes = sys.argv[1:]
path = 'docs/appcast.xml'
os.makedirs('docs', exist_ok=True)
try: feed = open(path).read()
except FileNotFoundError:
    feed = ('<?xml version="1.0" encoding="utf-8"?>\n<rss version="2.0" '
            'xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">\n  <channel>\n'
            '    <title>Dew Mail</title>\n    <link>https://github.com/benjustjammin/dewMail</link>\n  </channel>\n</rss>\n')
item = f'''    <item>
      <title>Dew Mail {version} ({build})</title>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.4</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <description>{html.escape(notes)}</description>
      <pubDate>{email.utils.formatdate()}</pubDate>
      <enclosure url="https://github.com/benjustjammin/dewMail/releases/download/{tag}/DewMail.dmg" {signature} type="application/octet-stream"/>
    </item>
'''
marker = '  </channel>' if '<item>' not in feed else '    <item>'
feed = feed.replace(marker, item + marker, 1)
open(path, 'w').write(feed)
EOF

gh release create $TAG $WORK/DewMail.dmg --repo $REPO --title "Dew Mail $VERSION ($BUILD)" --notes "$NOTES

Version $VERSION ($BUILD), for macOS 15.4 or later on Apple silicon Macs. Signed with a Developer ID and notarised by Apple. Updates itself from here on." --target main --latest
git add docs/appcast.xml && git commit -q -m "Appcast: Dew Mail $VERSION ($BUILD)"
echo "Released $TAG. Push to publish the update to installed copies: git push"
