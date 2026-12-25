# Control the server from Windows or macOS

[Tiếng Việt](README.vi.md)

After installation the Ubuntu server needs no screen. You paste one block on your own computer and the control panel opens.

## Once, at the server

1. In the Ubuntu Server installer, select **Install OpenSSH server**.
2. Run these and take a photo of the output:
   ```
   hostname -I
   ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
   ```
   The first prints the IP address, the second the `SHA256:...` fingerprint.
3. Give the server a fixed address in your router (DHCP reservation).

If `hostname -I` prints several addresses, use the one you already `ssh` to. Typing `http://<server-IP>:8686` in a browser does not work: a browser gives this device its key only on `https` or `localhost`, and over plain `http` your PIN would cross the network unprotected. The two ways in are the SSH tunnel below and [Tailscale](../README.md).

## Connect

Copy the block from the **release page**, where the version and SHA-256 are filled in. The files here are unfilled templates and refuse to run. `build/build.sh` writes the filled ones to `dist/client/`.

The blocks speak Vietnamese on a computer set to Vietnamese, else English. To choose, set the variable `IZZ_LANG` to `vi` or `en` before pasting.

| Your computer | File | How |
|---|---|---|
| Windows 10, 11 | `connect.ps1` | Open PowerShell (no administrator), paste the whole block |
| macOS, Linux | `connect.sh` | Open Terminal, paste the whole block. Later: `bash ~/.ssh/izz-immich-connect.sh` |

The first run asks for the IP and user name, creates a separate SSH key, asks for the **whole** fingerprint shown on the server (`SHA256:...`, paste it if you can), asks for the Ubuntu password once, installs the tool only if its SHA-256 matches, and opens `http://127.0.0.1:8686/` (Immich: `http://127.0.0.1:2283/`).

Later runs: paste again and press Enter twice. Keep the window open; it reconnects after a network drop. Closing it does not stop work on the server.

Only `izz-immich*` and `izz_immich*` files in `.ssh` are written. Your `~/.ssh/config` is not touched.

## Copy photos

`copy-photos.ps1` or `copy-photos.sh`, after connecting once. Files land in `~/izz-inbox/` on the server and each one is compared by SHA-256. Then use **Import a folder** in izz-immich. Your originals are not changed. The inbox uses extra space until you delete it yourself. For phone photos use the Immich app.

## Turn password login off

`disable-password.ps1` or `disable-password.sh`. A rollback is armed first, then the setting changes, then a new key login is tried. Without that proof, passwords come back after 10 minutes, or at the next boot. After this, losing the key means using the server's own screen and keyboard.

## Tailscale

A machine key expires after 180 days by default. In the Tailscale admin console, choose the server and **Disable key expiry**.

## Problems

- **HOST IDENTIFICATION HAS CHANGED:** usually the server was reinstalled. Make sure it is your server, delete `.ssh/izz-immich.known_hosts`, run again.
- **Port busy:** an old connection window is open, or Immich runs on this computer. Close it and run again.
- **No ssh on Windows:** Settings > Optional features > add **OpenSSH Client**.
