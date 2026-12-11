<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Mesh Monitor icon">
</p>

<h1 align="center">Mesh Monitor</h1>

<p align="center">
  A small macOS menu bar app that shows every unit of your mesh Wi-Fi system, how strong each one's signal is, roughly how far away it is, and which one your Mac is connected to right now.
</p>

<p align="center">
  <a href="https://meshmonitor.regular.engineer"><strong>meshmonitor.regular.engineer</strong></a>
  ·
  <a href="https://github.com/dmk1111/mesh-monitor/releases/latest">Download</a>
</p>

<p align="center">
  <img src="docs/panel-light.png" width="380" alt="Mesh Monitor panel in light mode">
  <img src="docs/panel-dark.png" width="380" alt="Mesh Monitor panel in dark mode">
</p>

## Why

Mesh systems decide for themselves which unit your Mac connects to, and macOS doesn't show you which one that is. When the Wi-Fi feels slow, the first question is usually whether you're on the main router or on a satellite at the other end of the flat. Mesh Monitor answers that at a glance: the menu bar shows the unit you're on, and clicking it shows all of them side by side.

## Features

- The menu bar shows a router icon and the name of the unit you're connected to, such as **Main** or **Living room**.
- The panel lists each unit with its signal strength, a rough distance estimate, and the signal on each band (5 GHz and 2.4 GHz). The unit you're on is highlighted and shows its current link speed.
- Units are discovered automatically, so there is nothing to configure. The unit that is also your router is labelled **Main router**, and the model name is filled in when the unit announces it.
- You can rename any unit with the pencil next to its name. Names stay with the device, even if your 2.4 GHz and 5 GHz bands use different network names.
- It follows light and dark mode, and it can open at login.
- It scans gently: when you open the panel, when your Mac switches units, and every two minutes in the background. That keeps it from disturbing video calls.

## Requirements

- macOS 14 Sonoma or later, on Apple silicon or Intel.
- Location access, because macOS only tells apps which access point you're connected to when they have it. Mesh Monitor never reads your location, and nothing leaves your Mac (see [Privacy](#privacy)).

## Install

1. Download the latest `MeshMonitor-<version>.zip` from the [Releases](https://github.com/dmk1111/mesh-monitor/releases) page.
2. Unzip it and move **MeshMonitor.app** to your **Applications** folder.
3. Open it. A router icon appears in the menu bar.
4. When macOS asks whether Mesh Monitor may use your location, click **Allow**. If you missed the prompt, turn on **MeshMonitor** under **System Settings → Privacy & Security → Location Services**.

### First launch of a build that isn't notarized

Releases are currently built without an Apple Developer ID, so macOS blocks the first launch with a message that it can't verify the developer. You only need to approve the app once:

1. Try to open Mesh Monitor, then close the warning.
2. Open **System Settings → Privacy & Security** and scroll down to the **Security** section.
3. Click **Open Anyway** next to the message about MeshMonitor, then confirm with your password or Touch ID.

If you prefer the Terminal, you can remove the download quarantine flag instead:

```sh
xattr -dr com.apple.quarantine /Applications/MeshMonitor.app
```

Once releases are signed with a Developer ID and notarized, these steps go away.

## How it works

Every access point that broadcasts the network your Mac is connected to belongs to your Wi-Fi system. A single unit usually has one radio per band, and the radios' hardware addresses (BSSIDs) sit just a few numbers apart, so Mesh Monitor groups radios with nearly identical addresses into one unit. That also catches radios that use a different network name, which is common when the 2.4 GHz band has its own name. Two radios that broadcast the same network on the same channel are never treated as one unit, because a single device can't do that. This keeps mesh kits with nearly sequential hardware addresses from being merged.

The unit whose hardware address matches your router's (taken from the Mac's ARP table) is shown as **Main router**. The others are numbered **Mesh point 1, 2, …** until you rename them. Model names come from the Wi-Fi Protected Setup information that many routers include in their broadcasts.

Units are remembered, so one that is out of range still appears as **Not in range**. Unnamed units that haven't been seen for two weeks are forgotten. On large networks, such as an office, the panel shows the unit you're on plus the strongest few.

### Limitations

- The distance is estimated from signal strength. Walls and floors weaken the signal, so a unit behind a wall looks farther away than it is. Treat the number as "closer or farther", not as a measurement.
- Grouping radios into units has been verified on a TP-Link Archer AX55 EasyMesh pair. If your system shows one unit as two tiles, or two units as one, please open an issue and attach a diagnostics file (see [Diagnostics](#diagnostics)).

## Build from source

You need Xcode 16 or later, or the Xcode command line tools with Swift 6.

```sh
git clone https://github.com/dmk1111/mesh-monitor.git
cd mesh-monitor
./build.sh install
```

`build.sh` has a few commands:

| Command | What it does |
| --- | --- |
| `./build.sh` | Builds `build/MeshMonitor.app` for your Mac's architecture |
| `./build.sh install` | Builds the app, copies it to `~/Applications` and launches it |
| `./build.sh check` | Runs the grouping checks and renders the panel screenshots into `build/previews` |
| `./build.sh release` | Builds a universal (Apple silicon and Intel) app and zips it into `build/` |
| `./build.sh icon` | Regenerates `Resources/AppIcon.icns` from `Tools/MakeIcon.swift` |
| `./build.sh site` | Regenerates the screenshots, share image and icons for the README and the website |

`VERSION` sets the version written into the app, and `SIGN_IDENTITY` chooses the signing certificate (see below).

## Signing

macOS ties the Location permission to the app's code signature. Which signature you use decides how often macOS asks again, and whether other people can open the app without extra steps.

### Ad-hoc signing (default)

`./build.sh` signs the app ad hoc, which needs no certificate. Every rebuild produces a new signature, so macOS asks for Location access again after each rebuild. This is fine for trying the app out.

### Stable local signing with a free Apple ID

A free Apple Developer account gives you an **Apple Development** certificate. Signing with it keeps the signature stable, so the Location permission survives rebuilds. It doesn't make the app open on other Macs without approval.

1. Open **Xcode → Settings → Accounts**, add your Apple ID, select your personal team and click **Manage Certificates…**.
2. Click **+** and choose **Apple Development**.
3. Find the certificate's full name:

   ```sh
   security find-identity -v -p codesigning
   ```

4. Build with it:

   ```sh
   SIGN_IDENTITY="Apple Development: Your Name (ABCDE12345)" ./build.sh install
   ```

### Self-signed certificate (no Apple account)

If you don't want to use an Apple ID, a self-signed certificate gives the same stable local signature.

1. Open **Keychain Access** and choose **Keychain Access → Certificate Assistant → Create a Certificate…**.
2. Name it `Mesh Monitor Local`, set **Identity Type** to **Self-Signed Root** and **Certificate Type** to **Code Signing**, then click **Create**.
3. Build with it:

   ```sh
   SIGN_IDENTITY="Mesh Monitor Local" ./build.sh install
   ```

The first time, macOS may ask whether `codesign` may use the key. Click **Always Allow**.

### Developer ID and notarization (for public releases)

To let anyone open the app without the **Open Anyway** step, releases need a **Developer ID Application** certificate, which requires a paid Apple Developer Program membership, and Apple has to notarize each build. The release workflow does both automatically once these repository secrets exist (**Settings → Secrets and variables → Actions**):

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_CERTIFICATE_P12` | The exported Developer ID Application certificate and its private key, as a base64-encoded `.p12` file |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | The password you chose when exporting the `.p12` file |
| `NOTARY_APPLE_ID` | The Apple ID email of the developer account |
| `NOTARY_TEAM_ID` | The 10-character Team ID from the Membership page of the developer account |
| `NOTARY_PASSWORD` | An app-specific password created at [account.apple.com](https://account.apple.com) under **Sign-In and Security** |

To create the `.p12` file, open **Xcode → Settings → Accounts → Manage Certificates…**, add a **Developer ID Application** certificate, then find it in **Keychain Access**, right-click it and choose **Export**. Encode it for the secret with `base64 -i DeveloperID.p12 | pbcopy`, and delete the exported file afterwards.

Without these secrets, the workflow still publishes a release, signed ad hoc, and the release notes explain the **Open Anyway** step.

## Releasing

Releases are built by GitHub Actions. Tag a commit and push the tag:

```sh
git tag v1.0.0
git push origin v1.0.0
```

The workflow runs the checks, builds a universal app with that version number, signs and notarizes it when the secrets are set, and publishes `MeshMonitor-<version>.zip` with its SHA-256 checksum on the Releases page.

## Diagnostics

If units are grouped wrongly on your system, turn on diagnostics, open the panel and click **Scan Now**:

```sh
defaults write engineer.regular.meshmonitor diagnostics -bool true
```

Mesh Monitor then writes the raw scan to `~/Library/Application Support/MeshMonitor/scan-dump.json`. The file contains the names and hardware addresses of nearby networks, so look through it before sharing it. Turn diagnostics off again with:

```sh
defaults delete engineer.regular.meshmonitor diagnostics
```

## Privacy

Mesh Monitor makes no network requests and sends nothing anywhere. It reads Wi-Fi scan results from macOS and runs the built-in `route` and `arp` commands to find your router's hardware address. Unit names and the hardware addresses it has seen are stored in the app's preferences on your Mac. The Location permission is only needed to read Wi-Fi details, and the app never asks macOS for your actual location.

## Website

The website at [meshmonitor.regular.engineer](https://meshmonitor.regular.engineer) is the static page in `site/`. It is deployed to GitHub Pages by the **Website** workflow whenever something in `site/` changes on `main`, and Cloudflare serves it under the custom domain.

Link previews use images rendered by `./build.sh site` from the same share card: `site/img/og.jpg` (1200×630) is the Open Graph and Twitter image for the website, and `docs/social-preview.png` (1280×640) is the repository's social preview, which GitHub only accepts as an upload under **Settings → General → Social preview**.

## License

Mesh Monitor is made by Dmytro Holysh at [regular.engineer](https://regular.engineer) and released under the [MIT License](LICENSE).
