<div align="center">

<img src="docs/icon.svg" width="88" height="88" alt="To Do TG Logo" />

# To Do TG

**Turn any Telegram group, channel, or forum topic into a clean, searchable Linux desktop To-Do & bug tracker.**

[![Flutter](https://img.shields.io/badge/Flutter-Linux_Desktop-02569B?style=flat-square&logo=flutter&logoColor=white)](https://flutter.dev)
[![Python](https://img.shields.io/badge/Telethon-Sync_Bridge-3776AB?style=flat-square&logo=python&logoColor=white)](https://docs.telethon.dev)
[![Gemini](https://img.shields.io/badge/Gemini-AI_Summary-4285F4?style=flat-square&logo=googlegemini&logoColor=white)](https://ai.google.dev)
[![Platform](https://img.shields.io/badge/Platform-Linux_x86__64_AppImage-FCC624?style=flat-square&logo=linux&logoColor=black)](#quick-start)

</div>

---

## Features

| Feature | What It Does |
| :--- | :--- |
| **Any Group, Channel, or Topic** | Paste any `t.me/group`, `t.me/group/topic_id`, `t.me/c/...`, or `@username` link on setup or in Settings. |
| **Two-Way Sync & Edit Tracking** | Syncs new messages, message edits, reactions, and media; supports pinning, custom tagging, archiving, and remote Telegram deletion. |
| **Smart Filtering & `#ID` Search** | Filter by **Bugs**, **Features**, **Changes**, **Pinned**, **Photos**, **Videos**, **Links**, or **Done Archive**, and jump straight to any message by searching `#<number>`. |
| **AI Summary (Gemini)** | Manually refresh a structured, point-by-point **Features & Bugs** breakdown powered by Gemini (`gemini-4-hydrogen`) with inline media, copy buttons, jump-to-message arrows, and auto-pruning on delete. |
| **In-App Media Preview & Copy** | Zoom/pan image lightbox and in-app video player (`ffmpeg` + `mpv` audio) with native GTK3 clipboard copy for actual images and video files. |
| **Dynamic PFP Theming** | Automatically extracts an accent color from your group/channel icon, tints surfaces and the GTK3 titlebar, or lets you pick any color with the Settings HSV picker. |

---

## Quick Start

1. Download **`To_Do_TG-x86_64.AppImage`** from Releases.
2. Make it executable and launch:
   ```bash
   chmod +x To_Do_TG-x86_64.AppImage
   ./To_Do_TG-x86_64.AppImage
   ```
3. On first launch:
   - Choose whether to **Install** to your app menu (with automatic Python/Telethon setup) or **Run Portable**.
   - Select your **Data Folder** (where messages, media, and cache are stored).
   - Paste your **Telegram Group, Channel, or Topic link**.
   - Connect your Telegram account using your `API ID` and `API Hash` from [my.telegram.org](https://my.telegram.org).
   - *(Optional)* Add your **Gemini API Key** in **Settings** to enable the AI Summary refresh.

---

## Build from Source

### Prerequisites
- Flutter SDK (Linux desktop enabled)
- `python3` (with `venv`)
- `ffmpeg` & `mpv` (for in-app video preview)
- GTK3 development libraries (`gtk+-3.0`)

### Build Release & AppImage
```bash
./app_release
```
The portable AppImage is created at:
```text
~/Downloads/Linux Release/To_Do_TG-x86_64.AppImage
```

---

## Data & Privacy

- All chat data (`messages.json`, `media/`, `chat_avatar.jpg`, `ai_summary_cache.json`, `telethon.session`) stays locally in your chosen Data Folder.
- App settings (`data_dir`, `gemini_api_key`, `custom_theme_color`) are stored locally at `~/.config/my_tg_todo_list/settings.json`.
- `data/` is excluded from Git via `.gitignore`.
