---
date: 2026-12-17
title: "Remote LUKS unlock compared: the app, manual SSH, Clevis and Tang"
description: "Three ways to unlock a LUKS-encrypted Linux server after a reboot, compared: LUKS Remote Unlocker, a manual SSH login to Dropbear, and automatic unlock with Clevis and Tang."
---

A server with an encrypted root disk needs its key after every reboot. There are three common ways to deliver it without standing in front of the machine.

## In short

| | LUKS Remote Unlocker | Manual SSH to Dropbear | Clevis and Tang |
| --- | --- | --- | --- |
| Who unlocks | You, with a tap on the phone | You, in a terminal | Nobody: the server unlocks itself |
| Needed on the server | `dropbear-initramfs` | `dropbear-initramfs` | Clevis in the initramfs |
| Needed elsewhere | An Android phone | Any SSH client | A Tang server the booting machine can reach |
| Several servers | One run, in parallel | One login after the other | Each on its own |
| Host key check | Pinned key, no way to accept a changed one during a run | `known_hosts`, and a prompt you can confirm in a hurry | Not applicable |
| Boot confirmed | Yes, by the SSH host key of the booted system | You log in again and look | No |
| Unattended reboots | No | No | Yes |
| A stolen server | Stays locked | Stays locked | Stays locked, unless it can still reach the Tang server |

## Manual SSH

Dropbear in the initramfs is the same server-side setup the app uses. You log in to the pre-boot port and type the passphrase:

```sh
ssh -p 2222 root@server
```

Nothing else is needed, and it works from any machine with an SSH client. The costs show with routine and with numbers: the passphrase is typed or pasted for every server, a changed host key is one confirmed prompt away from receiving it, and whether the server really came up is something you check by hand.

LUKS Remote Unlocker automates exactly this login. It keeps the SSH keys and passphrases in an encrypted vault, refuses a server whose pre-boot host key differs from the pinned one, runs many servers in parallel, and counts an unlock as done only when the booted system answers.

## Clevis and Tang

Clevis binds a LUKS key slot to a Tang server on the network. At boot, the server asks Tang to help it recover the key and unlocks without anyone involved. This suits fleets that must reboot unattended, for example after automatic updates.

The trade is a different one. A Tang server has to run and be reachable during every boot, and a machine that can reach it unlocks itself, whoever powered it on. The disk is protected once the server has left the network, not while it stands in it.

## Which one

- **Unattended reboots matter most:** Clevis and Tang.
- **A person should approve every unlock, and there are several servers:** LUKS Remote Unlocker.
- **One server, rarely rebooted, a laptop always at hand:** manual SSH is enough.

The approaches combine. LUKS key slots are independent, so a server can unlock through Tang in normal operation and keep a Dropbear login with its own passphrase as the way in when Tang is unreachable.

The server side for the app is described in the [setup guide](/setup/).
