#!/bin/bash
# Writes the update feed for a release: macOS/Direct/appcast.xml, one item describing the disk
# image (version, build, size, EdDSA signature) with the release notes. It is attached to the
# GitHub release next to Sweepwell.dmg, and installed copies read it from
# https://github.com/perseus-sepahi/sweepwell/releases/latest/download/appcast.xml (SUFeedURL).
#
#   scripts/make-appcast.sh <Sweepwell.dmg> <version> <build>
#
# The signature is made with Sweepwell's Sparkle private key, kept in the login keychain under the
# account "sweepwell" (generate_keys --account sweepwell). The public key is SUPublicEDKey in
# project.yml and macOS/Direct/sparkle-public-key.txt. Keep an exported copy somewhere safe
# (generate_keys --account sweepwell -x <file>): without it no later update can be signed, and
# installed copies would only take updates by hand.
# SPARKLE_KEY_FILE signs with an exported key file instead of the keychain.
set -euo pipefail
cd "$(dirname "$0")/.."

DMG="${1:?usage: make-appcast.sh <Sweepwell.dmg> <version> <build>}"
VERSION="${2:?version}"
BUILD="${3:?build}"
URL="https://github.com/perseus-sepahi/sweepwell/releases/download/v$VERSION/Sweepwell.dmg"
OUT=macOS/Direct/appcast.xml
NOTES="docs/release-notes-$VERSION.md"
SIGN=build.noindex/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update
[ -x "$SIGN" ] || { echo "error: Sparkle's sign_update is missing (run scripts/build-direct.sh)" >&2; exit 1; }
[ -f "$NOTES" ] || { echo "error: write $NOTES first" >&2; exit 1; }

if [ -n "${SPARKLE_KEY_FILE:-}" ]; then
    ATTRS="$("$SIGN" --ed-key-file "$SPARKLE_KEY_FILE" "$DMG")"
else
    ATTRS="$("$SIGN" --account sweepwell "$DMG")"
fi
case "$ATTRS" in *sparkle:edSignature=*length=*) ;; *) echo "error: sign_update gave no signature: $ATTRS" >&2; exit 1 ;; esac

# The release notes as HTML for the update window. The install paragraph is left out: an update
# needs no installing.
NOTES_HTML="$(python3 -I - "$NOTES" <<'PY'
import html, re, sys
text = open(sys.argv[1], encoding="utf-8").read()

def inline(s):
    s = html.escape(s, quote=False)
    s = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", s)
    s = re.sub(r"`(.+?)`", r"<code>\1</code>", s)
    s = re.sub(r"\[(.+?)\]\((https?://[^)]+)\)", r'<a href="\2">\1</a>', s)
    return s

def items(lines):
    """Bulleted lines, one level of nesting by indentation."""
    out, nested = [], []
    def close():
        if nested:
            out[-1] = out[-1][:-5] + "<ul>%s</ul></li>" % "".join(nested)
            nested.clear()
    for line in lines:
        body = inline(re.sub(r"^\s*- ", "", line))
        if line.startswith((" ", "\t")):
            nested.append("<li>%s</li>" % body)
        else:
            close()
            out.append("<li>%s</li>" % body)
    close()
    return "<ul>%s</ul>" % "".join(out)

out = []
for block in re.split(r"\n\s*\n", text.strip()):
    lines = [l for l in block.rstrip().splitlines() if l.strip()]
    if lines[0].startswith("**Install:**"):
        continue
    if lines[0].startswith("#"):
        out.append("<h3>%s</h3>" % inline(lines[0].lstrip("#").strip()))
        lines = lines[1:]
    if not lines:
        continue
    if all(re.match(r"\s*- ", l) for l in lines):
        out.append(items(lines))
    elif re.match(r"\s*- ", lines[-1]) and not re.match(r"\s*- ", lines[0]):
        first = next(i for i, l in enumerate(lines) if re.match(r"\s*- ", l))
        out.append("<p>%s</p>" % inline(" ".join(l.strip() for l in lines[:first])))
        out.append(items(lines[first:]))
    else:
        out.append("<p>%s</p>" % inline(" ".join(l.strip() for l in lines)))
print("\n".join(out).replace("]]>", "]]&gt;"))
PY
)"

PUBDATE="$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")"
mkdir -p "$(dirname "$OUT")"
cat > "$OUT" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Sweepwell</title>
    <link>https://github.com/perseus-sepahi/sweepwell</link>
    <description>Sweepwell releases</description>
    <language>en</language>
    <item>
      <title>Sweepwell $VERSION</title>
      <pubDate>$PUBDATE</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>https://github.com/perseus-sepahi/sweepwell/releases</sparkle:fullReleaseNotesLink>
      <description><![CDATA[
$NOTES_HTML
      ]]></description>
      <enclosure url="$URL" type="application/octet-stream" $ATTRS />
    </item>
  </channel>
</rss>
XML
xmllint --noout "$OUT"
echo "Wrote $OUT ($VERSION, build $BUILD)"
