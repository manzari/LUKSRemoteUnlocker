#!/usr/bin/env bash
# Self-test of luks-unlock-setup; runs as root in the container of `make test-setup`.
set -uo pipefail
cd "$(dirname "$0")"

TOOL=$PWD/luks-unlock-setup
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
FAILS=0
pass() { echo "PASS $1"; }
fail() {
	echo "FAIL $1${2:+ -- $2}"
	FAILS=$((FAILS + 1))
}
check() { if eval "$2"; then pass "$1"; else fail "$1" "${3:-}"; fi; }

check "shellcheck" 'shellcheck "$TOOL"'

# A stand-in for qrencode that keeps what the tool would draw.
mkdir -p "$TMP/bin" "$TMP/codes"
cat >"$TMP/bin/qrencode" <<EOF
#!/bin/sh
n=\$(ls "$TMP/codes" | wc -l)
cat >"$TMP/codes/\$n"
echo "[code \$n]"
EOF
chmod +x "$TMP/bin/qrencode"

DIR=/etc/dropbear/initramfs
IMAGE=$TMP/disk.img
OLD=FAKE-existing-passphrase
truncate -s 32M "$IMAGE"
printf '%s' "$OLD" | cryptsetup luksFormat --batch-mode --pbkdf pbkdf2 --pbkdf-force-iterations 1000 "$IMAGE" -
INITRD=$TMP/initrd.img
export LUKS_SETUP_DEVICES=$IMAGE LUKS_SETUP_INITRD=$INITRD

echo 'DROPBEAR_OPTIONS="-s -j -k"' >"$DIR/dropbear.conf"
rm -f "$DIR/authorized_keys" "$INITRD"
OUT=$("$TOOL" check 2>&1)
RC=$?
check "an unfinished setup fails the check" '[ $RC -ne 0 ]' "$OUT"
for text in "name no port" "do not force cryptroot-unlock" "holds no key" "No initramfs"; do
	check "check reports: $text" 'grep -q "$text" <<<"$OUT"' "$OUT"
done

echo 'DROPBEAR_OPTIONS="-p 2222 -s -j -k -I 180 -c cryptroot-unlock"' >"$DIR/dropbear.conf"
ssh-keygen -q -t ed25519 -N '' -C other -f "$TMP/other"
cp "$TMP/other.pub" "$DIR/authorized_keys"
touch "$INITRD"
OUT=$("$TOOL" check 2>&1)
RC=$?
check "a complete setup passes the check" '[ $RC -eq 0 ] && grep -q "Ready for remote unlock" <<<"$OUT"' "$OUT"

sleep 1
touch "$DIR/authorized_keys"
OUT=$("$TOOL" check 2>&1)
check "a stale initramfs is reported" 'grep -q "initramfs is older" <<<"$OUT"' "$OUT"
touch "$INITRD"

# device: yes to the key, Enter, yes to the passphrase, the existing passphrase, Enter.
OUT=$(printf 'y\n\ny\n%s\n\n' "$OLD" | PATH="$TMP/bin:$PATH" "$TOOL" device --name alpha --address 192.0.2.10 --label "phone a" 2>&1)
RC=$?
check "device runs through" '[ $RC -eq 0 ] && [ "$(ls "$TMP/codes" | wc -l)" -eq 3 ]' "$OUT"
KEY=$TMP/codes/0 PASSFILE=$TMP/codes/1 HOST=$TMP/codes/2
chmod 600 "$KEY"
PUBLIC=$(ssh-keygen -y -f "$KEY" 2>&1)
check "the key code is an OpenSSH private key" 'grep -q "^ssh-ed25519 " <<<"$PUBLIC"' "$PUBLIC"
check "its public key is in authorized_keys under the label" \
	'grep -qxF "$(cut -d" " -f1,2 <<<"$PUBLIC") phone a" "$DIR/authorized_keys"'
check "the key kept its other entries" 'grep -q " other$" "$DIR/authorized_keys"'
check "the passphrase code has 6 groups of 5" 'grep -qxE "([a-z2-9]{5}-){5}[a-z2-9]{5}" "$PASSFILE"' "$(wc -c <"$PASSFILE") bytes"
check "the new passphrase opens the disk" 'cryptsetup open --test-passphrase --key-file "$PASSFILE" "$IMAGE"'
check "the old passphrase still opens the disk" 'printf %s "$OLD" | cryptsetup open --test-passphrase --key-file - "$IMAGE"'
check "the output names the new key slot" 'grep -q "Added key slot 1 on" <<<"$OUT"' "$OUT"
check "no secret is in the output" '! grep -qF "$(cat "$PASSFILE")" <<<"$OUT" && ! grep -q "PRIVATE KEY" <<<"$OUT"'

FP=$(dropbearkey -y -f "$DIR/dropbear_ed25519_host_key" | awk '/^ssh-ed25519/ { print $2 }' | base64 -d | sha256sum | cut -d' ' -f1 | xxd -r -p | base64 | tr -d '=')
KEYFP=$(ssh-keygen -lf "$KEY" | cut -d' ' -f2)
check "the host code is valid JSON" 'jq -e . "$HOST" >/dev/null'
check "the host code names host, address, port and labels" \
	'[ "$(jq -r "[.format, .host.name, .host.preboot[0].host, .host.preboot[0].port, .host.sshKey.label, .host.passphrase.label] | join(\"|\")" "$HOST")" = "luks-remote-unlocker-host|alpha|192.0.2.10|2222|phone a|phone a" ]' "$(cat "$HOST")"
check "the host code pins the Dropbear host key" '[ "$(jq -r .host.prebootKey.fingerprint "$HOST")" = "SHA256:$FP" ]'
check "the host code carries the fingerprint of the new key" '[ "$(jq -r .host.sshKey.fingerprint "$HOST")" = "$KEYFP" ]'

# WRITE_FIXTURES=dir refreshes the fake fixtures the app tests read.
if [ -n "${WRITE_FIXTURES:-}" ]; then
	cp "$KEY" "$WRITE_FIXTURES/setup_key_fake"
	cp "$HOST" "$WRITE_FIXTURES/host_code_fake.json"
	qrencode -t ASCII -m 2 <"$HOST" >"$WRITE_FIXTURES/host_code_fake.qr.txt"
	chown --reference="$WRITE_FIXTURES" "$WRITE_FIXTURES"/setup_key_fake "$WRITE_FIXTURES"/host_code_fake.*
fi

# Declining both changes leaves the server alone and still shows a host code.
rm -f "$TMP/codes"/*
BEFORE=$(sha256sum "$DIR/authorized_keys" "$IMAGE")
OUT=$(printf 'n\nn\n' | PATH="$TMP/bin:$PATH" "$TOOL" device --name alpha --address 192.0.2.10 2>&1)
check "declined changes change nothing" '[ "$BEFORE" = "$(sha256sum "$DIR/authorized_keys" "$IMAGE")" ]'
check "the host code then names no credentials" \
	'[ "$(jq -c "[.host.sshKey, .host.passphrase]" "$TMP/codes/0")" = "[null,null]" ]' "$OUT"

echo "$FAILS failed"
[ "$FAILS" -eq 0 ]
