<div align="center">

<img alt="To Do TG" src="docs/readme/banner.svg" width="100%" />

<br/><br/>

<p align="center">
  <a href="#quick-start"><img alt="Download AppImage" src="docs/readme/b-download.svg" height="36" /></a>
  <img alt="Flutter Linux" src="docs/readme/b-flutter.svg" height="36" />
  <img alt="Telethon Sync" src="docs/readme/b-python.svg" height="36" />
  <img alt="Gemini Hydrogen" src="docs/readme/b-gemini.svg" height="36" />
  <img alt="Linux x86_64" src="docs/readme/b-linux.svg" height="36" />
</p>

<img alt="" src="docs/readme/divider.svg" width="100%" />

</div>

## <img alt="Features" src="docs/readme/h-features.svg" width="100%" />

- **Any Telegram Source** — Paste any `t.me/group`, `t.me/group/topic_id`, `t.me/c/...`, or `@username` link on setup or in Settings.
- **Live Sync & `#ID` Search** — Syncs new messages, edits, reactions, and media; filter by Bugs, Features, Changes, Media, or search `#<number>`.
- **AI Summary** — Manual-refresh Features & Bugs breakdown (`gemini-4-hydrogen`) with inline media, jump-to-message arrows, and auto-prune on delete.
- **In-App Media & Copy** — Zoomable image lightbox and `ffmpeg`/`mpv` video player with native GTK3 clipboard copy for actual images and videos.
- **Dynamic PFP Theme** — Extracts accent color from your group/channel icon to tint surfaces and the GTK3 titlebar, plus a live HSV color picker.

---

## <img alt="Quick Start" src="docs/readme/h-install.svg" width="100%" />

1. Run the AppImage:
   ```bash
   chmod +x To_Do_TG-x86_64.AppImage && ./To_Do_TG-x86_64.AppImage
   ```
2. Choose **Install** (or **Run Portable**), pick your **Data Folder**, paste your **Telegram link**, and sign in with your `API ID` & `API Hash` from [my.telegram.org](https://my.telegram.org).
3. *(Optional)* Add your **Gemini API Key** in **Settings** to enable AI Summary refresh.

---

## <img alt="Build from Source" src="docs/readme/h-build.svg" width="100%" />

Requires Flutter SDK (Linux), `python3` (`venv`), `ffmpeg`, `mpv`, and `gtk+-3.0`:

```bash
./app_release
```

Outputs `~/Downloads/Linux Release/To_Do_TG-x86_64.AppImage`.
