---
date: 2026-12-19
title: "Set up remote LUKS unlock on Debian and Ubuntu"
description: "Prepare a Debian or Ubuntu server for remote LUKS unlock: install dropbear-initramfs, add the app's SSH key, rebuild the initramfs and add the host in the app."
---

A server with an encrypted root disk stops in its initramfs after every reboot and waits for the passphrase. With Dropbear in the initramfs it also listens for SSH there, and LUKS Remote Unlocker can send the passphrase from your phone.

You need a Debian or Ubuntu server with a LUKS-encrypted root disk, root access to it, and the app on an Android phone. Keep a console (KVM, IPMI or the hoster's rescue console) within reach until the first remote unlock has worked.

## 1. Install Dropbear in the initramfs

```sh
apt install dropbear-initramfs
```

Then set the options in `/etc/dropbear/initramfs/dropbear.conf`:

```sh
DROPBEAR_OPTIONS="-p 2222 -s -j -k -I 180 -c cryptroot-unlock"
```

| Option | Meaning |
| --- | --- |
| `-p 2222` | Listen on port 2222, so the pre-boot system and the booted system do not share a port |
| `-s` | No password logins, SSH keys only |
| `-j -k` | No port forwarding |
| `-I 180` | Close a session that is idle for 180 seconds |
| `-c cryptroot-unlock` | Every login runs the unlock command and nothing else |

On older releases the directory is `/etc/dropbear-initramfs/` and the options file is called `config`.

The initramfs gets its address by DHCP unless `IP=` is set in `/etc/initramfs-tools/initramfs.conf`.

## 2. Add the SSH key of the app

In the app, open **Credentials** and generate an Ed25519 key. Its detail screen shows the public key as one `authorized_keys` line, with **Copy**, **Share** and a QR code.

Append that line to `/etc/dropbear/initramfs/authorized_keys` on the server.

Generate a separate SSH key on each device. One device can then be revoked by removing its line.

## 3. Rebuild the initramfs

```sh
update-initramfs -u
```

Run this again after every change to `dropbear.conf` or `authorized_keys`: both files are copied into the initramfs and have no effect until it is rebuilt.

## 4. Add a LUKS key slot for remote unlock

Add a dedicated passphrase in its own LUKS key slot, so a lost phone means removing one slot:

```sh
cryptsetup luksAddKey /dev/<disk>
```

In the app, add this passphrase under **Credentials**.

## 5. Read the pre-boot host key

Print the fingerprint of the Dropbear host key on the server:

```sh
dropbearkey -y -f /etc/dropbear/initramfs/dropbear_ed25519_host_key
```

The app pins this key and sends the passphrase only to a server that presents it.

## 6. Add the host in the app

Under **Hosts**, tap **Add host** and enter:

- the pre-boot address of the server and the port, 2222 with the options above,
- the SSH key from step 2,
- the passphrase from step 4,
- the fingerprint from step 5. Without it, the app shows the key on the first connect and asks you to compare it.

## Shortcut: the setup tool

The script `server/luks-unlock-setup` from the [source repository](https://git.hauptstadt.monster/manzari/LUKSRemoteUnlocker) covers steps 2 and 4 to 6. Copy it to the server and run it as root; it needs `qrencode` and `openssl`.

```sh
./luks-unlock-setup check
```

reads the setup and reports each point as passed or failed, with the fix for a failed one. It changes nothing.

```sh
./luks-unlock-setup device
```

creates a new SSH key and a new passphrase in a LUKS key slot of its own, asks before each of the two changes, and shows each once as a QR code in the terminal. It ends with the host code. In the app, scan the key and the passphrase under **Credentials**, then the host code under **Hosts**, **Add host**, **Scan QR code**. The host arrives with its address, port and pinned host key. Rebuild the initramfs afterwards (step 3).

## 7. Reboot and unlock

Reboot the server, then tap its lock in the app, or **Unlock all**. For each server the app

1. waits until the pre-boot SSH port answers,
2. checks the pinned host key and stops if it changed,
3. logs in with the SSH key of that server,
4. hands the passphrase to `cryptroot-unlock` and reads its result,
5. confirms the boot: the booted system has to answer with a different SSH host key than the pre-boot one.

**Boot check** in the host form offers other checks for the last step: a TCP port, an HTTP or HTTPS request that counts any answer of a web server, or a ping to a post-boot address of its own.

## Several reboots: the armed watch

For a maintenance window in which a server reboots several times, tap the shield button on the host list, choose the hosts and a time limit, and tap **Arm**. Until the limit the app unlocks each chosen host every time it returns to the pre-boot prompt. A host needs a pinned host key for this, from step 6 or from a first unlock. A wrong passphrase or a changed host key ends the watch.

## When a run stops

| Result | What it means |
| --- | --- |
| Pre-boot timeout | The pre-boot SSH port did not answer in time. Check the address and the port, and that Dropbear is part of the initramfs. |
| Host key mismatch | The server presented another key than the pinned one, so nothing was sent. If the Dropbear host key was replaced on purpose, pin the new one in the host form. |
| Auth failed | The server refused the login. Check that the public line of the key is in `authorized_keys` and that the initramfs was rebuilt after adding it. |
| Wrong passphrase | The server rejected the passphrase. The app does not try again on its own, because Debian allows three tries by default. |
| Unlocked, boot not confirmed | The passphrase was accepted, but the booted system did not answer in time, or the post-boot check of the host is off. |
| Already up | The server answered with its post-boot host key, so nothing was sent. |
| Watch ended | An armed watch reached its time limit. This is not an error. |

## Other distributions

This guide and the setup tool are for Debian and Ubuntu. **Unlock profile** in the host form also offers profiles for Fedora and RHEL with dracut-sshd, for Arch with the `encryptssh` hook of mkinitcpio-utils, and for ZFS native encryption with `zfsunlock`. They type the passphrase at the prompt of those systems and have not been tested on real servers yet.

## Back up and move

**Back up everything** in the settings writes the hosts, SSH keys and passphrases into one file, encrypted under a backup password. **Restore a backup** reads it on the same or on a new phone and adds what is missing there. **Send to another device** on the page of a host hands one server to another phone over QR codes. These codes are not encrypted, so nobody else and no camera may see the screen.

## Revoke a device

Remove the device's line from `/etc/dropbear/initramfs/authorized_keys`, rebuild the initramfs, and remove the LUKS key slot whose passphrase the device held.

More answers are in the [FAQ](/faq/).
