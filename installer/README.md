# ViStream Installer

Builds a traditional signed Windows installer (`setup.exe`) that installs to
`C:\Program Files\ViStream`, prompts for admin (UAC) at install time, adds
Start Menu + desktop shortcuts, and registers an uninstaller in
Add/Remove Programs. The installed app itself runs **without** elevation.

## Files

| File | Purpose |
|------|---------|
| `vistream.iss` | Inno Setup script (the installer definition) |
| `build_installer.ps1` | Signs the app, compiles the installer, signs `setup.exe` |
| `make_cert.ps1` | One-time: regenerates the self-signed dev code-signing cert |
| `vistream-selfsign.pfx` | Code-signing cert **(gitignored — never commit)** |
| `output/ViStream-Setup-<ver>.exe` | The finished installer **(gitignored)** |

## Build steps

```powershell
# 1. Build the release binary first
flutter build windows --release

# 2. Build + sign the installer
installer\build_installer.ps1
```

Output: `installer\output\ViStream-Setup-<version>.exe`

## Signing — self-signed vs CA

The current cert is **self-signed** (created by `make_cert.ps1`). It makes the
installer verifiably signed and installable, and it is trusted on the dev
machine because its `.cer` was imported into `CurrentUser\Root`. On **other**
people's machines, Windows SmartScreen will still show an
"unknown publisher" warning on first run, because they don't trust a
certificate we made ourselves.

### Current distribution stance (v1.0.0)

Shipping with the self-signed cert for now — a CA certificate will be added in
a future release. Users installing on other PCs will see the SmartScreen
"Windows protected your PC" screen once; tell them:

> Click **More info → Run anyway**. This appears because the app is not yet
> registered with a paid certificate authority — it will be signed with a
> trusted certificate in a future update.

### To ship publicly (remove the warning for everyone)

1. Buy a code-signing certificate from a CA (DigiCert, Sectigo, etc.).
   - Standard OV certs still trip SmartScreen until they build reputation.
   - **EV** certs are trusted by SmartScreen immediately.
2. Point `build_installer.ps1` at the CA cert instead of the self-signed PFX
   (change `$pfx` / `$pfxPass`, or switch to the `/n "Subject"` +
   hardware-token flow your CA provides). No other change needed.

The dev cert password is `vistream-dev` (self-signed, dev-only — not a real
secret, but still gitignored so it never lands in the repo).

## Version bumps

Update `AppVersion` in `vistream.iss` (and keep it in sync with `pubspec.yaml`)
before rebuilding.
