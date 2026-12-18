# Nexora

[简体中文](README.md) · **English**

| Your Mac | Download 0.5.1 for macOS 13 or later | Size |
| --- | --- | ---: |
| **Apple silicon (M series)** | [**Download for Apple silicon**](https://github.com/sq-t/Nexora/releases/download/v0.5.1/Nexora-0.5.1-arm64.dmg) | 29.7 MB |
| **Intel** | [**Download for Intel**](https://github.com/sq-t/Nexora/releases/download/v0.5.1/Nexora-0.5.1-x86_64.dmg) | 32.1 MB |

Choose **Apple menu → About This Mac** and check the chip or processor. Download only the DMG for your Mac. [Release notes and checksums](https://github.com/sq-t/Nexora/releases/tag/v0.5.1)

Nexora routes traffic on your Mac across multiple OpenVPN profiles, proxy servers, and your local network. You can reach internal services over a VPN, send selected websites through a proxy, and connect directly to nearby devices. The interface supports English and Simplified Chinese.

[Screenshots](#screenshots) · [Installation](#installation) · [Security alerts](#security-alerts) · [Getting started](#getting-started) · [Troubleshooting](#troubleshooting) · [Uninstall](#uninstall) · [Build from source](#build-from-source)

## Screenshots

Click an image to enlarge it. These screenshots show the Nexora 0.5.1 interface with sample VPN profiles, subscriptions, connection status, data usage, and latency values.

| Overview · Active server and VPN destinations | Proxy Servers · Data usage and latency |
| :---: | :---: |
| [![Smart Routing with a selected proxy and three VPN profiles](docs/screenshots/en/overview.png)](docs/screenshots/en/overview.png) | [![Subscription allowance, expiration date, server protocols, and latency results](docs/screenshots/en/nodes.png)](docs/screenshots/en/nodes.png) |

| OpenVPN · Domains and subnets per profile | Routing Rules · Test a URL before connecting |
| :---: | :---: |
| [![Engineering profile with two domains, a subnet, and automatic DNS](docs/screenshots/en/vpn.png)](docs/screenshots/en/vpn.png) | [![The more specific Engineering domain takes precedence over the Office domain](docs/screenshots/en/routing.png)](docs/screenshots/en/routing.png) |

## Installation

> [!IMPORTANT]
> Nexora 0.5.1 uses an ad hoc app signature. The PKG lacks a Developer ID Installer signature and Apple has not notarized this release. The installer needs administrator approval to install an on-demand system routing service. Verify the source before proceeding.

1. **Check the download.** The filename ends in `arm64.dmg` for Apple silicon or `x86_64.dmg` for Intel. Use the instructions below to verify the SHA-256 checksum.
2. **Quit any earlier version.** Stop routing, then quit Nexora from the menu bar. If Applications contains another edition such as 0.4.1, move that app out of the folder first. Keep your saved configuration.
3. **Run the installer.** Double-click the DMG, then double-click the PKG inside. Follow the prompts to approve installation. If macOS blocks the file, see [Security alerts](#security-alerts).
4. **Open Nexora.** Eject the disk image and launch Nexora from Applications. In **Settings**, check that **System routing service** shows **Installed**. Installation alone does not start routing.

<details>
<summary>Verify the DMG with SHA-256</summary>

Open Terminal, type `shasum -a 256` followed by a space, drag the downloaded DMG into the Terminal window, and press Return. Compare all 64 characters at the start of the output with the entry for your file.

```text
f9901b8cdfcb99424b386de99cc53cbc395e592c3767cf16483e27385fffbafa  Nexora-0.5.1-arm64.dmg
5a1e2e60f37332a376ad9cb5b1bba9fe9e86b8616297b474d4ad783271d16969  Nexora-0.5.1-x86_64.dmg
```

A match confirms that your copy matches the published file. It cannot establish that the software is safe. If the values differ, stop and download a fresh copy from the links above.

</details>

## Security alerts

### macOS cannot verify the developer or check for malicious software

**Only consider an exception if you trust the source, have verified the filename and checksum, and accept the risks of running unnotarized software.** If in doubt, cancel. If macOS reports malware or damage, follow the table below instead.

1. Note which file macOS blocked and click **Done** or **Cancel**. The alert may refer to the PKG during installation or to Nexora.app at first launch.
2. Go to **Apple menu → System Settings → Privacy & Security** and scroll to **Security**.
3. Check the filename next to the alert. For that file only, click **Open Anyway**. Some versions show **Open** first.
4. Confirm your identity and the request to open the file. If the installer appears, follow its prompts.

**No button?** Opening the DMG alone may not trigger a check of the PKG. Make sure you tried opening the specific file inside. The option is usually available for about an hour after an attempt. If it has expired, try opening that file again. On a managed Mac, contact your administrator if policy prevents approval.

### Other alerts

| What you see | What to do |
| --- | --- |
| Damaged file, disk image that will not mount, or checksum mismatch | Discard that copy. Download again and verify SHA-256. Stop if the error persists. |
| Malware detected, a warning that the file will damage your Mac, or automatic removal to Trash | **Stop immediately.** Do not restore or force-open the file. Save the warning and report it to the project maintainer. |
| Administrator approval | Verify that you just launched the Nexora installer. Installing the service requires approval. Starting and stopping routing normally require no further administrator prompts. |
| Keychain access | Nexora needs access to open an existing encrypted configuration. Click **Unlock Configuration** and confirm which app is asking before you grant access. |

Keep macOS security checks and file quarantine in place. See Apple’s guides to [opening apps safely](https://support.apple.com/en-us/102445) and [allowing an individual app](https://support.apple.com/guide/mac-help/mh40617/mac).

## Getting started

Bring your own VPN profiles, proxy subscriptions, or individual servers. You can use either type of connection on its own or combine them.

### Add a work VPN

1. On **Overview**, click **Import VPN Profile**, or click **+** next to **VPN Profiles** in the sidebar. You can import several `.ovpn`, `.conf`, or `.tblk` profiles at once.
2. Enter credentials if your server requires them. Leave both fields blank for certificate-only authentication. DNS defaults to **Automatic**.
3. Under **Destinations**, enter one domain, IP address, or CIDR block per line for each profile. Use **Import Destinations** to add a list. Click **Save Changes** or press **⌘S**.

For example, assign `team.example` to Office and `dev.team.example` plus `10.20.8.0/24` to Engineering. Requests to `git.dev.team.example` use Engineering because its domain is more specific. Requests to `wiki.team.example` use Office. Replace these examples with your own destinations.

### Add a proxy server

1. Open **Proxy Servers → Add Subscription** and paste your provider’s HTTPS subscription URL. For a single server, choose **Add Server** and paste a share link or enter the connection details manually.
2. Expand a subscription. Click **Test Latency** to test the group or the waveform icon to test one server. Click a server card to select it. Running a test leaves your selection unchanged.
3. Choose a default policy under **Routing Rules**. To proxy only specific websites, choose **Direct**, then use **Add Rule** or **Import Rules** to specify the domains.

| Default policy | How unmatched domains connect |
| --- | --- |
| Smart Routing | With a proxy configured, mainland China and LAN destinations connect directly. Other domains use the selected server. |
| Global Proxy | All unmatched public domains use the selected server. |
| Direct | Connections use the local network. |

Nexora checks VPN destinations first, followed by custom rules, online rules, and the default policy. If you connect to an IP address directly, it stays on the local connection unless an IP or subnet rule matches, even under Global Proxy.

### Check and start routing

1. Paste a URL, domain, or IP address into **Routing Rules → Test a Rule** to preview the route. Then open **Overview → Check Configuration**. Both checks run locally and cannot verify credentials or connectivity.
2. Turn off other VPNs, system proxies, or proxy auto-configuration (PAC) scripts that control system traffic. Click **Start Routing**. Verify connectivity with a non-sensitive destination first. Each VPN connects on demand when you access a matching destination.
3. Routing continues when you close the window. Use the menu bar to reopen Nexora, stop routing, or quit. Stop routing before editing VPN profiles or routing rules.

## Troubleshooting

### Why is the system routing service unavailable or missing?

If the status is **Unavailable**, click **Open Login Items** and check Nexora’s background permission in [Login Items & Extensions](https://support.apple.com/guide/mac-help/mtusr003/mac). If it says **Not installed** or the service version does not match, quit Nexora and run the full PKG from the correct DMG. Copying the app alone leaves the service uninstalled.

### Why does an internal IP work while its domain fails?

Add the domain itself to the VPN profile’s **Destinations**. If neither the server nor the profile supplies DNS, expand **Destinations → DNS** and enter the internal DNS address provided by your administrator. If only your browser fails, check whether it uses a separate DNS resolver that bypasses macOS.

### How do I connect automatically after login?

In **Settings**, enable **Launch at Login** to open Nexora when you sign in and **Connect on Launch** to start routing when the configuration is available. If you have to unlock the configuration manually, click **Start Routing** afterward.

### What if connectivity breaks after routing starts?

Stop routing from the menu bar. Check for another VPN, system proxy, or PAC script. After switching networks, restart routing and reconnect existing sessions. This version has no kill switch. Remove subscription URLs, keys, certificates, and internal addresses from any issue report.

## Uninstall

Stop routing. In **Settings**, turn off **Launch at Login**, click **Remove Service…**, and approve the request. Quit Nexora and move it from Applications to Trash. Deleting the app alone leaves the service registered. Removing the service preserves your personal configuration.

## Build from source

You need macOS, Command Line Tools, Python 3, and Go 1.26.12. The repository excludes installers, compiled cores, and personal settings. The first build downloads upstream source, routing data, and Go dependencies. Run these commands from the repository root to build version 0.5.1 for your current architecture.

```sh
python3 Tools/Prepare.py --refresh-geo
arch=$(uname -m)
GOPROXY=https://proxy.golang.org,direct bash Core/rebuild.sh "$arch"
bash Bundled/build.sh "$arch"
bash Bundled/test.sh "$arch"
```

`--refresh-geo` checks downloads against the SHA-256 digests in the upstream GitHub release and updates the local data and `Vendor/Geo/sha256`. Omit it if you already have the matching snapshot. You can set `arch` to `arm64` or `x86_64` explicitly. Find the installer in `dist/0.5.1/`.

Both installers for version 0.5.1 (build 31) passed offline checks. Installation and routing have yet to be verified on macOS 13 or physical Intel Macs.

- [Bundled service and verification](Bundled/README.md) · [Core license](Core/LICENSE) · [Routing data sources](Vendor/Geo/README.md)
- [0.5.0 Network Extension prototype](Native/README.md) · [0.4.1 local edition and technical notes](docs/0.4.1.md)

The linked project guides are in Simplified Chinese.
