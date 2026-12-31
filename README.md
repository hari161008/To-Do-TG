<div align="center">

<img alt="To Do TG" src="docs/readme/banner.svg" width="100%" />

<br/><br/>

<p align="center">
  <a href="#quick-start"><img alt="Download AppImage" src="docs/readme/b-download.svg" height="34" /></a>
  <img alt="Flutter Desktop" src="docs/readme/b-flutter.svg" height="34" />
  <img alt="Telethon Sync" src="docs/readme/b-python.svg" height="34" />
  <img alt="Gemini Hydrogen" src="docs/readme/b-gemini.svg" height="34" />
  <img alt="Linux x86_64" src="docs/readme/b-linux.svg" height="34" />
</p>

<img alt="" src="docs/readme/divider.svg" width="100%" />

</div>

## Quick Facts

<div align="center">

<table>
<tr>
  <td align="center" width="150"><b>App Name</b><br/><sub>To Do TG</sub></td>
  <td align="center" width="170"><b>Platform</b><br/><sub>Linux Desktop (x86_64)</sub></td>
  <td align="center" width="170"><b>Sync Engine</b><br/><sub>Telethon (User Session)</sub></td>
  <td align="center" width="180"><b>AI Summary</b><br/><sub><code>gemini-4-hydrogen</code></sub></td>
  <td align="center" width="150"><b>Package</b><br/><sub>Portable AppImage</sub></td>
</tr>
</table>

</div>

<br/>

<div align="center"><img alt="" src="docs/readme/divider.svg" width="100%" /></div>

<a id="about"></a>

## <img alt="About" src="docs/readme/h-about.svg" width="100%" />

**To Do TG** turns any Telegram group, channel, or forum topic into a fast, structured Linux desktop tracker.

- Paste any `t.me/group`, `t.me/group/topic_id`, `t.me/c/...`, or `@username` link on first launch or in Settings
- Automatic accent color extraction from your group/channel PFP, tinting surfaces and the GTK3 titlebar (plus a live HSV color picker)
- All chat data (`messages.json`, `media/`, `telethon.session`, `ai_summary_cache.json`) stays locally in your chosen folder

<br/>

<div align="center"><img alt="" src="docs/readme/divider.svg" width="100%" /></div>

<a id="features"></a>

## <img alt="Features" src="docs/readme/h-features.svg" width="100%" />

| Category | Capabilities |
| :--- | :--- |
| **Telegram Sync** | Fetches new messages, message edits, reactions, and group/channel banner; supports pinning, custom tags, archiving, and remote Telegram deletion. |
| **Smart Filters & `#ID` Search** | Filter by **Bugs**, **Features**, **Changes**, **Pinned**, **Photos**, **Videos**, **Links**, or **Done Archive**, and search `#<number>` to jump straight to any message. |
| **AI Summary** | Manual-refresh **Features & Bugs** breakdown using `gemini-4-hydrogen` with full unreduced bullet points, inline media, jump-to-message arrows, and auto-pruning on delete. |
| **In-App Media & Copy** | Zoom/pan image lightbox and in-app video player (`ffmpeg` + `mpv` audio) with native GTK3 clipboard copy for actual images and video files. |
| **Dual-Pane Settings** | Balanced two-column desktop layout for Appearance & Theme Picker, Storage, Telegram Link, Gemini API Key, and Clear Data. |

<br/>

<div align="center"><img alt="" src="docs/readme/divider.svg" width="100%" /></div>

<a id="quick-start"></a>

## <img alt="Quick Start" src="docs/readme/h-install.svg" width="100%" />

1. Download **`To_Do_TG-x86_64.AppImage`** from Releases and run it:
   ```bash
   chmod +x To_Do_TG-x86_64.AppImage
   ./To_Do_TG-x86_64.AppImage
   ```
2. On first launch:
   - Choose **Install** (adds app menu entry & sets up Python Telethon automatically) or **Run Portable**.
   - Pick your **Data Folder** and paste your **Telegram Group, Channel, or Topic link**.
   - Sign in with your `API ID` and `API Hash` from [my.telegram.org](https://my.telegram.org).
   - *(Optional)* Enter your **Gemini API Key** in **Settings** to enable AI Summary refresh.

<br/>

<div align="center"><img alt="" src="docs/readme/divider.svg" width="100%" /></div>

<a id="build"></a>

## <img alt="Build from Source" src="docs/readme/h-build.svg" width="100%" />

**Prerequisites:** Flutter SDK (Linux desktop), `python3` (`venv`), `ffmpeg`, `mpv`, and GTK3 dev libraries (`gtk+-3.0`).

```bash
./app_release
```

Outputs the portable AppImage to `~/Downloads/Linux Release/To_Do_TG-x86_64.AppImage`.
