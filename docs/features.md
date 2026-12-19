# Features

What LUKS Remote Unlocker does today, and what is planned. The reasons behind the design are in [design.md](design.md); the command-line tool has its own reference in [packages/unlock_cli/README.md](../packages/unlock_cli/README.md).

- [Available](#available)
- [Planned](#planned)

## Available

### Unlock runs

- Unlock one host, a group or all hosts. Hosts run in parallel, each with its own live log.
- Each host goes through the same steps: check whether it is already up, wait for the pre-boot SSH port, verify the pinned host key, log in, hand the passphrase to the unlock command, wait for the booted system.
- The boot is confirmed. An unlock counts as done only when the booted system answers with a different SSH host key than the pre-boot one. The other options are a plain TCP check, an HTTP or HTTPS check that counts any answer of a web server, a ping check for a booted system with an address of its own, and no check at all.
- A rejected passphrase stops the host. The app never tries again on its own, because Debian allows three tries by default.
- A run can be cancelled at any point.
- One fingerprint, face or password prompt per run opens the vault, and only the records that run needs are decrypted.
- On Android a run continues with the screen off, in a foreground service with a notification.
- Every host ends in one of these results: Unlocked, Already up, Unlocked but boot not confirmed, Wrong passphrase, Host key mismatch, Auth failed, Pre-boot timeout, Cancelled, Error. A host of an armed watch that ran to its time limit ends as Watch ended.

### Armed watch

For a maintenance window in which servers reboot several times: one fingerprint, face or password, and the app unlocks the chosen hosts every time they come back to the pre-boot prompt.

- **Start.** The shield button on the host list asks for the hosts and a time limit of 30 minutes, 1, 2 or 4 hours (2 hours is preset). `luks-unlock watch` does the same on the command line, with `--limit`.
- **What it does.** For each host the watch waits until a pre-boot address presents the pinned pre-boot key, unlocks, waits for the boot, and starts over. While a host is up, it looks at the pre-boot addresses every 10 seconds.
- **Secrets.** The keys and passphrases of the chosen hosts are decrypted once and stay in memory until the watch ends. Then they are overwritten.
- **Pinned keys only.** A host needs a pinned pre-boot key to be watched; a watch never asks to accept a new key.
- **How it ends.** At the time limit, with "End watch", or when one host reports Wrong passphrase or Host key mismatch, which ends the watch for all hosts. A rejected login ends it for that host. Other errors are logged and tried again after 30 seconds.
- **Platforms.** Android, where the foreground service keeps the watch going with the screen off and the notification shows until when it is armed, the Linux desktop app and the command line. Not on iOS, which does not let an app work in the background for that long.

### Hosts

- Name, group, login user and an enabled switch.
- Several pre-boot addresses, each with its port, tried in order.
- One SSH key and one passphrase per host, picked from the credentials. A host with several encrypted disks can have a different passphrase per disk.
- Post-boot address, port and check type, with timeouts for the wait before and after the unlock.
- A pinned pre-boot host key, confirmed by its SHA-256 fingerprint on first connect or pasted in advance.
- A switch for legacy SSH algorithms, for old Dropbear versions.
- A getting-started checklist on the empty host list.

### SSH keys

- Generate an Ed25519 key in the app.
- Import an existing private key from a file, by pasting it or by scanning a QR code: OpenSSH (Ed25519, RSA, ECDSA), PEM RSA or EC, with or without a key passphrase. The key is decrypted once and stored in the vault.
- Show the public key as an `authorized_keys` line, copy it, share it or show it as a QR code.
- One key can serve many hosts. The key's page lists the hosts that use it.
- A private key is never shown. It leaves the app only when its server is sent to another device, see below, and inside an encrypted full backup.

### Disk passphrases

- Named passphrases. One passphrase can serve several hosts, and its page lists them.
- Typed in, or scanned from a QR code when a passphrase is added or replaced.
- Hidden by default. Reveal asks for the fingerprint, face or password again.
- Never copied to the clipboard.
- Stored and sent as the exact UTF-8 bytes that were typed, with no trailing newline.

### QR code scanner

A private key or a disk passphrase gets onto the phone without passing through another app: no separate scanner app, no file manager, no clipboard, no messenger.

- **Where.** A "Scan QR code" button on the screen that imports an SSH key, next to the file picker and the paste field, and on the form that adds or replaces a disk passphrase.
- **SSH key.** The code holds the private key as text, in any format the import accepts. A scanned key takes the same path as a key from a file: if it is encrypted, the app asks for the key passphrase, then it stores the key in the vault. A code that holds no private key is refused and the scanner stays open.
- **Disk passphrase.** The content of the code becomes the passphrase, byte for byte. One trailing newline is removed, because a code made from a file usually carries the newline at the end of that file. A scanned passphrase is not shown in the form.
- **Inside the app.** The camera preview and the decoder are part of the app. The code is decoded on the device, without a network connection and without Google Play services, so the F-Droid build works the same way.
- **Secret handling.** The scanned bytes are held in memory only and overwritten after the import. They never reach the clipboard, a log or a file, and no camera image is saved. The scanner closes after one code, and it releases the camera while the app is in the background.
- **Permission.** Android asks for the camera permission when the scanner opens for the first time. Without it, the file picker and the paste field work as before. The app needs no camera permission for anything else.
- **Platforms.** Android, and iOS once that build is finished. The Linux desktop app and the command line keep the file import.
- **Size limit.** One QR code holds at most 2953 bytes. An Ed25519 key is about 400 bytes and scans easily. RSA keys are much larger, and a 4096-bit RSA key does not fit, so it still needs the file import.

`qrencode -t ANSIUTF8 -r unlock_ed25519`, run in the folder of the key, draws the code in the terminal and writes no image file.

### Setup tool for the server

`server/luks-unlock-setup` runs on the server, checks whether the server is ready for remote unlock, and shows QR codes that the app scans. With it, a new host is added without typing an address, a fingerprint or a key.

**Check.** `luks-unlock-setup check` reads the setup and reports each point as passed or failed, with the fix for a failed one. The check changes nothing on the server.

- The distribution is Debian or Ubuntu, and the root disk is LUKS-encrypted.
- `dropbear-initramfs` is installed.
- The Dropbear options name a port and force `cryptroot-unlock` as the command.
- The pre-boot `authorized_keys` file exists and holds at least one key.
- The initramfs network is not switched off. Without an `IP=` setting it asks for an address by DHCP.
- The initramfs is newer than the Dropbear configuration and the `authorized_keys` file. If it is older, `update-initramfs -u` has not run since the last change.
- The pre-boot host key is of a type the app accepts without the legacy switch.

**Host code.** `luks-unlock-setup host` shows a QR code with a JSON document that describes the host, in the format the configuration export uses for a host: name, pre-boot addresses and port, login user, post-boot port, and the pre-boot host key with its SHA-256 fingerprint. The code contains no secret. The app scans it with "Scan QR code" on the "New host" screen, shows what it is about to add, and adds the host after one confirmation. Because the fingerprint is read on the server itself, the host key is pinned from the start and the first connection needs no confirmation.

**Credential codes.** `luks-unlock-setup device` creates the credentials for one device and shows each as a QR code, as the setup guide recommends: one SSH key per device and a LUKS key slot of its own.

- A new Ed25519 key. The tool adds the public key to the pre-boot `authorized_keys` file and shows the private key as a code once. The private key exists in the memory of the script only and is never written to the server's disk.
- A new random passphrase in a LUKS key slot of its own, shown as a code once. `cryptsetup` itself asks for an existing passphrase; the tool does not see it.

These two steps are the only ones that change the server, and the tool asks before each. After each secret code it clears the terminal. The host code that follows names the key and the passphrase by their labels, so a host scanned after them is ready to unlock. The initramfs still has to be rebuilt with `update-initramfs -u`; the tool says so and leaves it to you.

**Form.** One Bash script for Debian and Ubuntu, run as root in a terminal, which draws the codes in the terminal with `qrencode` and writes no image file. A new key needs `openssl`.

### Transfer one server to another device

One app hands a single server to another: the host with its settings, the SSH key it uses, and its disk passphrases. Other servers and their credentials are not part of the transfer. It runs over QR codes from screen to camera, so it needs no network, no cable and no other app.

- **Scope.** One host per transfer: its addresses, pinned host key and other settings, its unlock profile, its SSH key with the private half, its passphrase and the passphrases of its single disks. To move several servers, the transfer is repeated for each.
- **Sending.** "Send to another device" on the page of a host asks for the fingerprint, face or password again, then shows the warning below. The QR codes appear only after the user has confirmed it, and the screen closes when the vault locks.
- **Receiving.** "Scan QR code" on the "New host" screen opens the in-app scanner. After the last code the app shows what it is about to import, and on confirmation stores the key and the passphrases in its own vault and adds the host, all or nothing. A key that is already stored (same fingerprint) and a passphrase that is already stored (same label, same content) are used as they are. A label that is taken by something else gets "(imported)" added. A host whose name exists is not imported.
- **Not encrypted.** The codes carry the private key and the passphrases in clear. Anyone who sees or films the screen during the transfer has them. There is no PIN and no password on the transfer.
- **Warning.** Before the codes appear, the app says that they contain the private key and the disk passphrases of this server unprotected, and that the transfer must happen where nobody else and no camera can see the screen: no public place, no shared office, no window behind the phone, no video call or screen sharing.
- **Several codes.** The payload is compressed and split into codes of at most 600 bytes, which a phone reads easily from another screen. The sending device shows the codes one after another with "Previous" and "Next", each with its number and the total, and the receiving phone scans them in any order and shows which are still missing. A code of another transfer is refused. A damaged code fails the whole transfer, and nothing is imported.
- **Secret handling.** The codes exist only on the screen, which blocks screenshots like the rest of the app. Nothing is written to a file, and the codes are gone when the screen is closed. On the receiving phone the scanned data stays in memory until it is in the vault, then it is overwritten.
- **Independent vaults.** The secrets are encrypted again under the receiving phone's own vault key. The two phones share no vault key, fingerprint or recovery password.
- **Platforms.** Receiving needs the scanner: Android, and iOS once that build is finished. The Linux desktop app can send.

After a transfer both devices hold the same SSH key and the same passphrases, so they cannot be revoked separately on that server. The setup guide recommends one key per device for this reason.

### Unlock profiles

A profile says how a server is unlocked: the command, and one of two ways to hand over the passphrase.

- **stdin.** The command runs without a terminal, the passphrase goes to its standard input, and the exit code is the result. This is the built-in `cryptroot-unlock` profile for Debian and Ubuntu.
- **pty.** The command runs in a pseudo-terminal, and the passphrase is typed when the output matches the profile's prompt pattern. Optional patterns name the output that means done and the output that means the passphrase was rejected. A second prompt for the same disk also counts as Wrong passphrase, and a passphrase is never typed twice for one disk. When the server closes the connection after the passphrase, as a booting system does, the boot check decides the result.
- **Presets for other systems,** all with the pty driver: Fedora and RHEL with `dracut-sshd` (`systemd-tty-ask-password-agent --watch`, which also fits Arch with the systemd hooks), Arch with the `encryptssh` hook of mkinitcpio-utils, and ZFS native encryption with `zfsunlock`. These three follow the documented prompts of the systems and have not been tested on real servers yet.
- Built-in profiles are read-only. A copy lets you change the command and, for a pty profile, the patterns.
- The command line has the same presets as `profile:` in the hosts file, and `prompt_regex`, `success_regex` and `failure_regex` for your own.

### Vault and security

- Every private key and passphrase is encrypted with XChaCha20-Poly1305 under one random vault key.
- On phones a fingerprint or face releases the vault key through the device's secure hardware. A recovery password (Argon2id) is the second way in, and the only one on Linux.
- The device PIN can be allowed as a fallback; this is off by default.
- The recovery password can be added, changed and removed. The vault can be locked at any time, and reset if it can no longer be opened.
- A changed host key stops that host before login. A run has no way to accept it anyway; pinning a new key is a separate step in the host form.
- Android backups and device transfer are switched off, and screenshots are blocked.
- Passphrases are stripped from every log.
- No account, no telemetry, no cloud. The app talks only to the servers you configure.

### History and configuration

- Every run is kept in a history, with the result and the sanitized log of each host. The history can be cleared.
- The configuration can be exported and imported. The export contains hosts and profiles but no secrets.

### Encrypted full backup

One file with everything: hosts, custom profiles, SSH keys with their private halves and disk passphrases. It is for moving to a new phone and for the day a device is lost.

- **Create.** "Back up everything" in the settings asks for the fingerprint, face or password again, then for a backup password of at least 10 characters, typed twice. The file goes to the save dialog on Linux and to the share sheet on Android.
- **Encryption.** The content is compressed and encrypted with XChaCha20-Poly1305 under a key that Argon2id derives from the backup password (64 MiB, 3 passes), the same primitives as the vault. Host names, labels and addresses are inside the encrypted part. Nobody can reset the password; without it the file cannot be read.
- **Restore.** "Restore a backup" takes the file and its password, shows what it is about to add, and adds it after one confirmation, all or nothing. The secrets are encrypted again under the vault of this device, so a restore on a new phone works with that phone's own fingerprint and recovery password.
- **Only what is missing.** Nothing that is already on the device is changed. A host whose name exists is skipped. A key that is already stored (same fingerprint) and a passphrase that is already stored (same label, same content) are used as they are; a label taken by something else gets "(imported)" added. Pinned host keys come back with their hosts.
- **Not in the backup.** The run history, the settings and the vault's own password.
- **Platforms.** The app on Android and Linux. The command line keeps its own vault files, which can be copied as they are.

### Help and settings

- In-app help: first steps, server setup and what each result of a run means.
- Light and dark theme.
- Settings link the source code, the privacy policy, the terms and the imprint, and can share the app or send feedback.

### Platforms

| Platform | Status |
| --- | --- |
| Android (7.0 and later) | Works |
| Linux desktop | Works |
| Command line (`luks-unlock`) | Works |
| iOS | Not finished and not yet tested on a device |

Servers: Debian and Ubuntu with `dropbear-initramfs`. Presets for Fedora and RHEL (`dracut-sshd`), Arch (mkinitcpio) and ZFS exist but are not tested on real servers yet. The setup tool is for Debian and Ubuntu only.

### Command line

- `luks-unlock unlock` runs the same engine from a YAML file of hosts, for one host, a group or all.
- `luks-unlock watch` is the armed watch: it stays armed for a time limit and unlocks the selected hosts every time they reboot.
- Keys and passphrases come from files and standard input, or from an encrypted vault with `vault`, `key` and `secret` commands.
- The exit status is `0` only if every selected host ended Unlocked or Already up, so the tool fits into scripts.

## Planned

### Later

In this order unless priorities change:

1. **More distributions, tested.** The prompt driver and the presets for Fedora and RHEL, Arch and ZFS are in the app; each preset still has to be confirmed against a real server.
2. **macOS and Windows** builds.
3. **iOS**, finished and tested on a device.
