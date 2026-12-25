# izz-immich

**A tool for running an Immich photo server at home, v4.1.0**

[English](README.md) | [Tiếng Việt](README.vi.md)  
[Changelog](CHANGELOG.md) | [Technical Specification](TECHNICAL-SPECIFICATION.md) | [Đặc tả kỹ thuật](TECHNICAL-SPECIFICATION.vi.md)

`izz-immich` installs, backs up, updates and repairs an Immich photo server. One tool, two ways in:

- **A control panel** in your browser, for everyday work.
- **A terminal menu** (`sudo izz-immich`), for everything, restore included.

It runs as root and can destroy data when misused. Have a backup before any big step.

> **v4.1.0 is experimental.** It has passed the automated tests, including a real Immich on GitHub's machines, and the author has used all its features on one real home server: restarting the machine, the Telegram bot, opening the page through Tailscale, a phone. That is a single machine, and your hardware may differ. Try it on a spare machine first, or use [v3.4.1](https://github.com/dhd-voz/izz-immich/tree/404fd3f575fcba7daf89e8e6de704c76e433f3f9), which has only the terminal menu.

## You need

- Ubuntu 24.04 LTS and `sudo`.
- Internet access to download Docker, Immich and packages.
- For the control panel: Python 3.12 or newer (Ubuntu 24.04 has it) and a browser with WebCrypto.
- A separate disk for backups is strongly advised.

On other `apt` systems the tool runs in Safe Mode: it installs and removes no packages and leaves drivers alone.

## Install

Download the release, check the file, then install the control panel:

```bash
curl -fsSLO https://raw.githubusercontent.com/dhd-voz/izz-immich/main/release/v4.1.0/izz-immich.sh
curl -fsSLO https://raw.githubusercontent.com/dhd-voz/izz-immich/main/release/v4.1.0/SHA256SUMS
sha256sum --ignore-missing -c SHA256SUMS
sudo bash izz-immich.sh web install
```

The third line must print `izz-immich.sh: OK`. It catches a damaged or incomplete download; it cannot protect you if the repository itself is taken over.

The last command then:

1. Asks for the language (it suggests the one of your computer) and for you to accept the terms.
2. Checks the machine for unusual signs. You are usually asked to look and type `install` to go on (see "Checking for unusual signs").
3. Copies the tool to `/usr/local/bin/izz-immich` and starts the page. From here on you type `sudo izz-immich`.
4. Asks for a 6-digit PIN.
5. Prints a pairing code and the `ssh` line that opens the page.

For the menu only, run `sudo bash izz-immich.sh`. Without the control panel installed, run `sudo bash izz-immich.sh` wherever this document says `sudo izz-immich`.

Note: `izz-immich.sh` in the root of the repository is source code and cannot install the control panel. Use the file in [release/](release/), or build it with `build/build.sh` and run `dist/izz-immich.sh`.

## Open the page from Windows or macOS

The page listens on the server itself only (`127.0.0.1:8686`), never on the network. From another computer you go through SSH.

Why `http://<server-IP>:8686` does not work: a browser gives this device its key only on `https` or `localhost`, and over plain `http` your PIN would cross the network unprotected. So there are two ways in: an SSH tunnel, or Tailscale (both below). If the server has several IP addresses, use the one you already `ssh` to.

**Easiest:** paste the connection block (PowerShell on Windows, Terminal on macOS). It makes a separate SSH key, installs the tool on the server if needed, keeps the connection and opens the page. See [client/README.md](client/README.md).

**By hand:** run this on your computer, leave the window open, then open `http://127.0.0.1:8686`:

```bash
ssh -N -L 127.0.0.1:8686:127.0.0.1:8686 user@server-IP
```

**Through Tailscale** (works on a phone): the server must be signed in to Tailscale with HTTPS Certificates enabled. Then, on the server:

```bash
sudo izz-immich web tailscale
```

The page is then at `https://<machine>.<tailnet>.ts.net:10443`. Undo with `sudo izz-immich web tailscale off`.

## Pairing a device, and the PIN

A new device is paired once. Get a code on the server and type it on the page:

```bash
sudo izz-immich web pair
```

- The code works once and expires after 10 minutes. Whoever has it can control the machine.
- A paired device is remembered for 30 days counted from its last visit. After that, pair again.
- A device belongs to the exact address it was paired at. Changing the port or the tailnet name, or switching between `127.0.0.1`, `localhost` and the Tailscale address, means pairing again.
- The browser needs WebCrypto. Very old browsers are refused.

**The PIN** is set in the terminal only, never on the page. It is asked during `web install`. To change it or if you forgot it:

```bash
sudo izz-immich web pin-reset
sudo izz-immich web review    # look at unusual changes on the server and accept the normal ones
```

The page asks for the PIN to install Immich, update Immich, choose the backup disk, update the tool and remove another device. Five wrong tries lock it for 15 minutes, doubling each time. Whoever holds an unlocked paired device can still see everything and start the lighter actions without the PIN.

## Off, on, check, remove

```bash
sudo izz-immich web status    # is the page working
sudo izz-immich web off       # close the page, also after a reboot
sudo izz-immich web on        # open it again
sudo izz-immich web remove    # remove the page; photos, backups and history stay
```

`web off` also withdraws the page's Tailscale address and `web on` publishes it again. While the page is off, its port stays reserved and only shows a notice, so no other program can pose as the page. If that ever happened, every device must be paired again. The Telegram bot may only reach the internet and your current DNS server: after changing network or DNS, run `sudo izz-immich telegram on` again. Backups and alerts keep running while the page is off.

If port 8686 is busy: `sudo izz-immich web install --port 8687`. Devices then have to be paired again. If the page is published through Tailscale, run `web tailscale off` first. The blocks in `client/` only connect to port 8686.

## Fix buttons

The page lists each problem, explains it briefly and, where it is safe to do so, offers a button: start Docker, start or repair Immich, free disk space (old images, logs, apt cache), mount the data or backup disk, turn the backup schedule back on, back up now, verify the backup, test a restore, connect Tailscale. It shows what will change before doing it, measures again afterwards, and does not report success if the check fails.

The page never restores, deletes, formats, downgrades or changes the firewall. For those it only shows the terminal command.

The first installation of Immich can also be done from the page.

## Phone alerts

**Off by default.** They need the control panel installed. The easiest way: `sudo izz-immich`, choose **Control panel, alerts, security, tool update**, then **Phone alerts**. There you set up ntfy, send a test, mute it or turn it off, and open the menu of the Telegram bot. The page shows the state of the Telegram bot under Settings; it cannot change either.

### Telegram bot

The bot tells you about problems and answers your questions. **It only looks**: no command repairs, updates or restarts anything.

```bash
sudo izz-immich telegram setup           # connect a bot: create it with @BotFather, paste the token, pair your phone
sudo izz-immich telegram pair            # add a person, for example your partner
sudo izz-immich telegram people          # who is paired; to remove someone: telegram unpair N
sudo izz-immich telegram summary 07:00   # daily summary, off to stop it (off by default)
sudo izz-immich telegram status          # does the bot work
sudo izz-immich telegram test            # send a test message
sudo izz-immich telegram off             # stop it; on starts it again, remove deletes it and its token
```

In Telegram, use the buttons under each message or send `/status`, `/issues`, `/backup`, `/disk`, `/updates`, `/mute 8`, `/unmute`, `/language` or `/help`. Each person has their own language, English or Vietnamese.

- Every message with measurements says when they were taken. If they are more than 3 minutes old or cannot be read, the bot says UNKNOWN.
- Choose more notifications with `telegram notify backup|security|jobs on|off`.
- Only people paired with a one-time code get answers, and only in a private chat. Strangers and groups get nothing.
- Messages pass through Telegram and are stored on its servers, without end-to-end encryption. They never contain photos, file names, e-mail addresses, IP addresses, passwords, paths or logs. If the page is published through Tailscale, they contain its Tailscale address.
- The bot only connects outwards, opens no port, and runs as its own user without administrator rights.

### ntfy

With [ntfy](https://ntfy.sh):

```bash
sudo python3 -I /opt/izz-immich/web/collector.py --setup-ntfy
sudo python3 -I /opt/izz-immich/web/collector.py --test-alert
```

The first command prints a topic name; subscribe to it in the ntfy app. Anyone who knows the topic can read the messages, so keep it private. Your own ntfy server address can follow `--setup-ntfy`.

Silence or turn off ntfy:

```bash
sudo python3 -I /opt/izz-immich/web/collector.py --mute 8      # quiet for 8 hours, 0 to unmute
sudo python3 -I /opt/izz-immich/web/collector.py --alerts-off
```

An ntfy message is a fixed sentence with a problem code, with no host names, addresses or paths. Either way, a problem must be seen in 3 measurements in a row; it is repeated daily while it lasts, and a recovery is reported. A server that is switched off sends nothing.

## Backup

Set it up on the page (Backup) or in the menu. The disk must already be formatted as ext4, xfs or btrfs. It runs every night at 03:17.

Each run holds the database, the photos and videos, and the configuration.

- **Old copies are kept:** a photo deleted in Immich stays on the backup disk. When a file changes, the old copy moves to `versions/` before the new one is written. Old original photos are never deleted automatically. Database sets older than 14 days are cleaned up, always keeping the 3 newest good ones.
- **Unusual changes:** if more than 20 originals changed or vanished, or the number of photos or users drops sharply, everything is kept, nothing is deleted and you are told. If you did it yourself: open **Check the backup** in the menu and accept (or run `sudo /usr/local/bin/izz-immich-backup.sh accept`). If not, do not accept and delete nothing.
- **Hash checks:** part of the backup disk is read back every night (about 20 minutes). To read all of it, verify the backup on the page or in the menu.
- **Restore test:** monthly, the newest database copy is loaded into a temporary database without network, then photos and users are counted and photo files looked up. Without enough space it is skipped and reported. The page and the menu can start it at once. A failed test, damaged files and unusual changes are shown on the main screen of the menu.
- **Unplugged copy:** connect a third disk, open **Check the backup** in the menu and choose the offline copy (or run the first command below to see its UUID, then again with the UUID), then unplug the disk and keep it elsewhere. No disk is formatted. You are reminded after 35 days.

```bash
sudo /usr/local/bin/izz-immich-backup.sh offline
sudo /usr/local/bin/izz-immich-backup.sh offline <UUID>
```

**The backup disk holds the database password, the GPS positions in your photos and face data.** The tool does not encrypt it; whoever has the disk can read it. For encryption use LUKS (for example with the Disks app) and unlock it before use.

A backup is not a single point in time: the database is saved first, the photos afterwards.

## Restore

In the terminal only, and not from a plain SSH session. Start `tmux` first, so a dropped connection cannot leave the database half loaded:

```bash
tmux new -s izz
sudo izz-immich
```

Switch to advanced mode, "Backup & restore", "Restore from a backup set". The old database is kept so the tool can return to it if the restore fails.

## Updates

**Immich:** from the page (PIN) or the menu. A fresh, complete backup is made first, then the update, then a check. If the new version has started but the check fails, the tool does not downgrade; use Repair. Use Immich v3.4.3 or later: it fixes a flaw that allowed code to run through an uploaded file.

**izz-immich:** self-update is **off** because this version has no key to check signatures. To move to a newer version, download it as in "Install" and run `sudo bash izz-immich.sh web install`. See [docs/SIGNING.md](docs/SIGNING.md).

**Coming from v3.x:** open `sudo izz-immich` once so that the backup job is replaced by the new one.

## Moving to Immich v4

Choose it on the Updates page (PIN) or in the menu under **Update Immich**. Immich v3.4.3 or later must be running.

The tool backs up, test-restores that very backup, then upgrades and counts photos, users and albums again. **There is no way back from v4 to v3** except restoring the backup. The Immich app on every phone must be v3 or later. A new installation still starts on v3. Moving the database to PostgreSQL 19 is a separate, optional step in the terminal menu.

## Checking for unusual signs

The tool looks at a few common footholds: extra accounts with root rights, `ld.so.preload`, programs running from temporary folders, an open Docker API, unknown privileged containers. It also looks for waiting security updates. It only reads and reports.

**Finding nothing does not mean the machine is clean.** An intruder with root can hide.

With suspicious signs the control panel is not installed.

**Baseline:** without one the tool cannot tell which SSH keys, services or ports are new, so the page says "Check incomplete" and installation asks you to look first. To save one, choose **Check for unusual signs** in the menu, read the result and type `save`. Do this only on a machine you trust. On a suspicious machine it is refused unless you type a separate confirmation. After you add services or keys yourself, or update the tool, review again and save a new baseline.

## The terminal menu

`sudo izz-immich` has a simple and an advanced mode, in Vietnamese and English. The language can be changed at **Đổi ngôn ngữ / Change language**. It also installs, opens, closes and removes the control panel, makes pairing codes, imports photos from external disks (APFS, NTFS, exFAT, ext4, btrfs, Synology disks; read-only), configures GPUs (NVIDIA, Intel, AMD), limits Immich to Tailscale access, repairs, migrates to another machine and runs diagnostics.

## Known limits

- This release has been used for real on one server only. Other hardware may show problems nobody has seen yet, so keep backups.
- No self-update yet (no signing key).
- Alerts are set up in the menu or by command. The page does not say whether ntfy is on.
- ntfy messages are written in both languages.
- No restore from the control panel.
- The page runs one job at a time.
- Going from Immich v4 back to v3 means restoring the backup.
- "Undo" of Tailscale-only mode puts back the earlier copy of `docker-compose.yml`, so later edits to it are lost.

## Main paths

| Purpose | Path |
|---|---|
| Immich | `/opt/immich-app` |
| Tool state | `/var/lib/izz-immich` |
| Log | `/var/log/izz-immich.log` |
| Backup disk | `/mnt/immich-backup` |
| Control panel | `/opt/izz-immich` |

## License

MIT. See [LICENSE](LICENSE). Author: **DHD@VOZ**
