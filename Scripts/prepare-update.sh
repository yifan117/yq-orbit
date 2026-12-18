#!/bin/bash
# Prepare a matching archive and signed appcast in the local build folder.
# This never changes Netlify, GitHub, or an existing live feed.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${ORBIT_OUTPUT_DIR:-.build}
tools=.build/artifacts/sparkle/Sparkle/bin
account=com.yifan117.Orbit.Updates
plist="$output/Orbit.app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw -o - "$plist")
build=$(plutil -extract CFBundleVersion raw -o - "$plist")
minimum=$(plutil -extract LSMinimumSystemVersion raw -o - "$plist")
[[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ && "$build" =~ ^[1-9][0-9]*$ && "$minimum" =~ ^[0-9]+(\.[0-9]+)*$ ]]
[[ "$(plutil -extract SURequireSignedFeed raw -o - "$plist")" == true ]]
[[ "$(plutil -extract SURequireFeedBundleIdentifier raw -o - "$plist")" == true ]]
[[ "$(plutil -extract SUVerifyUpdateBeforeExtraction raw -o - "$plist")" == true ]]
[[ "$(plutil -extract SUPublicEDKey raw -o - "$plist")" == "$("$tools/generate_keys" --account "$account" -p)" ]] || {
  echo 'Sparkle signing key mismatch.' >&2
  exit 1
}
bash Scripts/package-customer.sh
manual_archive="$output/orbit-mac.zip"
archive="$manual_archive"
stage=$(mktemp -d "$output/appcast.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
if [[ -n "${ORBIT_RELEASE_TAG:-}" ]]; then
  [[ "$ORBIT_RELEASE_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || exit 1
  tag_version=${ORBIT_RELEASE_TAG#v}
  [[ "$tag_version" == "$version" || "$tag_version" == "$version"-* ]] || exit 1
  # Use identical verified installer bytes under a distinct asset name so
  # GitHub counts Sparkle update transfers independently of manual downloads.
  archive="$stage/orbit-update.zip"
  cp "$manual_archive" "$archive"
  cmp -s "$manual_archive" "$archive"
  download="https://github.com/yifan117/yq-orbit/releases/download/$ORBIT_RELEASE_TAG/orbit-update.zip"
else
  digest=$(shasum -a 256 "$archive" | awk '{print $1}')
  download="https://account.getorbitmac.com/v1/update.zip?sha256=$digest"
fi
size=$(stat -f %z "$archive")
signature=$("$tools/sign_update" --account "$account" -p "$archive")
"$tools/sign_update" --account "$account" --verify "$archive" "$signature"
cat > "$stage/orbit.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Orbit for Mac</title>
    <sparkle:bundleIdentifier>com.yifan117.Orbit</sparkle:bundleIdentifier>
    <item>
      <title>Orbit $version (Build $build)</title>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$minimum</sparkle:minimumSystemVersion>
      <enclosure url="$download" length="$size" type="application/octet-stream" sparkle:edSignature="$signature" />
    </item>
  </channel>
</rss>
XML
"$tools/sign_update" --account "$account" "$stage/orbit.xml"
"$tools/sign_update" --account "$account" --verify "$stage/orbit.xml"
if [[ -n "${ORBIT_RELEASE_TAG:-}" ]]; then
  mv "$archive" "$output/orbit-update.zip"
  archive="$output/orbit-update.zip"
fi
mv "$stage/orbit.xml" "$output/orbit.xml"
echo "Prepared $output/orbit.xml and $archive locally. No deployment performed."
