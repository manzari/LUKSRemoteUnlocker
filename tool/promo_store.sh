#!/bin/sh
# Renders captioned 1080x1920 Play Store screenshots from build/promo-shots into build/promo-store.
set -eu
# Without shared-mime-info librsvg cannot tell that the embedded screenshot is a PNG.
apk add -q --no-cache rsvg-convert imagemagick font-inter shared-mime-info >/dev/null

# source | headline 1 (white) | headline 2 (amber) | sub line
SHOTS='run-dark|One tap,|many servers.|Hosts unlock in parallel, each with a live log
hosts-light|Every server|in one list.|Unlock one host, a group or all of them
host-key-light|Pinned|host keys.|The passphrase only goes to a server you confirmed
vault-light|Encrypted|vault.|Fingerprint or face opens it, a password recovers it
key-light|An SSH key|per device.|Generate it in the app, share the public line
run-detail-light|Boot|confirmed.|Every run is kept with its sanitized log
host-form-light|Your setup,|your rules.|Fallback addresses, per-disk passphrases, boot check
start-light|Guided|first steps.|A checklist leads from server setup to the first unlock'

# librsvg only loads images from the SVG directory or below, so the temp SVG sits in build/.
SRC=build/promo-shots
OUT=build/promo-store
mkdir -p "$OUT"

n=0
echo "$SHOTS" | while IFS='|' read -r src l1 l2 sub; do
  n=$((n + 1))
  scene=${src%-light}
  scene=${scene%-dark}
  img="promo-shots/$src.png"
  if [ ! -f "$SRC/$src.png" ]; then
    echo "skip: $SRC/$src.png not found" >&2
    continue
  fi
  nn=$(printf '%02d' "$n")
  svg="build/.store-$nn.svg"
  png="$OUT/$nn-$scene.png"
  sed -e "s|@IMG@|$img|" -e "s|@L1@|$l1|" -e "s|@L2@|$l2|" -e "s|@SUB@|$sub|" promo/store-shot.svg > "$svg"
  rsvg-convert -w 1080 -h 1920 "$svg" -o "$png"
  rm "$svg"
  # Play rejects a PNG with an alpha channel.
  magick "$png" -alpha off -strip "PNG24:$png"
  chown "${HOST_UID:-0}:${HOST_GID:-0}" "$png"
done
chown "${HOST_UID:-0}:${HOST_GID:-0}" "$OUT"
