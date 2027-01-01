#!/usr/bin/env python3
"""Telethon + Export CLI bridge for the My TG To Do List Flutter desktop app."""

from __future__ import annotations

import argparse
import asyncio
import base64
from contextlib import asynccontextmanager
import fcntl
import json
import os
import platform
import re
import shutil
import socket
import subprocess
import sys
import tempfile
from datetime import datetime
from pathlib import Path
from typing import Any

from bs4 import BeautifulSoup, Tag
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from telethon import TelegramClient
from telethon.errors import FloodWaitError, SessionPasswordNeededError
from telethon.tl.types import (
    DocumentAttributeFilename,
    DocumentAttributeVideo,
    Message,
    MessageMediaDocument,
    MessageMediaPhoto,
)

import os
APP_DIR = Path(__file__).resolve().parent
DATA_DIR = Path(os.environ["MY_TG_DATA_DIR"]) if os.environ.get("MY_TG_DATA_DIR") else (APP_DIR / "data")
MEDIA_DIR = DATA_DIR / "media"
MESSAGES_FILE = DATA_DIR / "messages.json"
ARCHIVED_FILE = DATA_DIR / "archived.json"
META_FILE = DATA_DIR / "local_meta.json"
CONFIG_FILE = DATA_DIR / "config.json"
CONFIG_ENC_FILE = DATA_DIR / "config.json.enc"
TODOS_MD_FILE = DATA_DIR / "todos.md"
SESSION_FILE = DATA_DIR / "telethon"
SESSION_ENC_FILE = DATA_DIR / "telethon.session.enc"

VAULT_MAGIC = b"MYTGENC1"
VAULT_KEYRING_ATTRS = ("app", "my_tg_todo_list", "kind", "vault_master_key")
_CACHED_MASTER_KEY: bytes | None = None

DEFAULT_EXPORT = Path("/home/hari/Antigravity Workspace/ChatExport_2026-12-30")
DEFAULT_CHAT = ""
DEFAULT_TOPIC_ID = 0


def load_json(path: Path, default: Any) -> Any:
    if not path.exists():
        return default
    return json.loads(path.read_text(encoding="utf-8"))


def save_json(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")


def _xdg_config_dir() -> Path:
    return Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config")) / "my_tg_todo_list"


def _get_or_create_master_key() -> bytes:
    """Return 256-bit master key from OS Keyring (secret-tool), with 0600 keyfile fallback."""
    global _CACHED_MASTER_KEY
    if _CACHED_MASTER_KEY is not None:
        return _CACHED_MASTER_KEY

    secret_tool = shutil.which("secret-tool")
    if secret_tool and os.environ.get("DBUS_SESSION_BUS_ADDRESS"):
        try:
            res = subprocess.run(
                [secret_tool, "lookup", *VAULT_KEYRING_ATTRS],
                capture_output=True,
                timeout=5,
            )
            if res.returncode == 0 and res.stdout.strip():
                raw = base64.urlsafe_b64decode(res.stdout.strip())
                if len(raw) == 32:
                    _CACHED_MASTER_KEY = raw
                    return raw
            # Not found yet -> generate and store in OS Keyring
            new_key = os.urandom(32)
            encoded = base64.urlsafe_b64encode(new_key)
            store = subprocess.run(
                [secret_tool, "store", "--label=My TG To Do List Vault Key", *VAULT_KEYRING_ATTRS],
                input=encoded,
                capture_output=True,
                timeout=5,
            )
            if store.returncode == 0:
                _CACHED_MASTER_KEY = new_key
                return new_key
        except Exception:
            pass

    # Headless/fallback keyfile with strict 0700/0600 permissions
    cfg_dir = _xdg_config_dir()
    cfg_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(cfg_dir, 0o700)
    key_file = cfg_dir / ".vault_key"
    if key_file.exists():
        raw = base64.urlsafe_b64decode(key_file.read_text(encoding="utf-8").strip())
        if len(raw) == 32:
            _CACHED_MASTER_KEY = raw
            return raw
    new_key = os.urandom(32)
    tmp = key_file.with_suffix(".tmp")
    tmp.write_text(base64.urlsafe_b64encode(new_key).decode("ascii"), encoding="utf-8")
    os.chmod(tmp, 0o600)
    os.replace(tmp, key_file)
    _CACHED_MASTER_KEY = new_key
    return new_key


def _derive_subkey(master_key: bytes, salt: bytes, aad: bytes) -> bytes:
    return HKDF(
        algorithm=hashes.SHA256(),
        length=32,
        salt=salt,
        info=aad,
    ).derive(master_key)


def vault_encrypt(plaintext: bytes, purpose: str) -> bytes:
    """Encrypt bytes with AES-256-GCM + HKDF-SHA256 key separation."""
    master_key = _get_or_create_master_key()
    salt = os.urandom(16)
    nonce = os.urandom(12)
    aad = f"my_tg_todo_list:v1:{purpose}".encode("utf-8")
    subkey = _derive_subkey(master_key, salt, aad)
    ct = AESGCM(subkey).encrypt(nonce, plaintext, aad)
    return VAULT_MAGIC + salt + nonce + ct


def vault_decrypt(blob: bytes, purpose: str) -> bytes:
    """Decrypt and authenticate AES-256-GCM vault envelope."""
    if len(blob) < len(VAULT_MAGIC) + 16 + 12 + 16 or not blob.startswith(VAULT_MAGIC):
        raise ValueError(f"Invalid encrypted vault format for {purpose}")
    offset = len(VAULT_MAGIC)
    salt = blob[offset : offset + 16]
    nonce = blob[offset + 16 : offset + 28]
    ct = blob[offset + 28 :]
    aad = f"my_tg_todo_list:v1:{purpose}".encode("utf-8")
    subkey = _derive_subkey(_get_or_create_master_key(), salt, aad)
    return AESGCM(subkey).decrypt(nonce, ct, aad)


def _atomic_write_secret(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp.{os.getpid()}")
    tmp.write_bytes(data)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def _secure_unlink(path: Path) -> None:
    if not path.exists():
        return
    try:
        size = path.stat().st_size
        if size > 0:
            with path.open("r+b") as f:
                f.write(b"\x00" * size)
                f.flush()
                os.fsync(f.fileno())
    except Exception:
        pass
    try:
        path.unlink()
    except Exception:
        pass


def encrypt_secret_str(secret: str, purpose: str) -> str:
    if not secret:
        return ""
    blob = vault_encrypt(secret.encode("utf-8"), purpose)
    return "v1:" + base64.urlsafe_b64encode(blob).decode("ascii")


def decrypt_secret_str(token: str, purpose: str) -> str:
    s = (token or "").strip()
    if not s:
        return ""
    if not s.startswith("v1:"):
        return s
    blob = base64.urlsafe_b64decode(s[3:].encode("ascii"))
    return vault_decrypt(blob, purpose).decode("utf-8")


def write_todos_md() -> str:
    payload = load_json(MESSAGES_FILE, {"title": "To Do (For Dev)", "messages": []})
    meta = load_json(META_FILE, {})
    lines = [f"# {payload.get('title', 'To Do (For Dev)')}", ""]
    for m in payload.get("messages", []):
        if m.get("type") != "message":
            continue
        mid = str(m["id"])
        m_meta = meta.get(mid, {})
        tags = m_meta.get("tags", [])
        pinned = "[PINNED] " if m_meta.get("pinned") else ""
        tag_str = f" `[{', '.join(tags)}]`" if tags else ""
        sender = m.get("from_name", "Unknown")
        date = m.get("full_date") or m.get("time", "")
        text = (m.get("plain_text") or "").strip()
        fwd = m.get("forwarded")
        if not text and fwd:
            text = (fwd.get("plain_text") or "").strip()
        media = m.get("media", []) + (fwd.get("media", []) if fwd else [])
        media_note = f" *(media: {', '.join(x.get('kind', 'file') for x in media)})*" if media else ""
        lines.append(f"- **#{mid}** {pinned}({sender}, {date}){tag_str}: {text or '(media only)'}{media_note}")
    out = "\n".join(lines) + "\n"
    TODOS_MD_FILE.write_text(out, encoding="utf-8")
    return str(TODOS_MD_FILE)


def parse_telegram_link(raw_link: str) -> tuple[str | int, int, str]:
    s = raw_link.strip()
    if not s:
        raise ValueError("Please paste a Telegram group, channel, or topic link.")

    # Handle @username directly
    if s.startswith("@") and "/" not in s:
        username = s.lstrip("@").strip()
        if not username:
            raise ValueError("Invalid Telegram username.")
        return username, 0, f"https://t.me/{username}"

    # Strip protocol and domain
    clean = s
    for prefix in ("https://", "http://"):
        if clean.lower().startswith(prefix):
            clean = clean[len(prefix):]
            break
    for domain in ("t.me/", "telegram.me/", "telegram.dog/"):
        if clean.lower().startswith(domain):
            clean = clean[len(domain):]
            break

    # Extract optional ?topic=123 query param
    query_topic = 0
    if "?" in clean:
        path_part, query_part = clean.split("?", 1)
        for kv in query_part.split("&"):
            if kv.startswith("topic=") and kv[6:].isdigit():
                query_topic = int(kv[6:])
        clean = path_part

    parts = [p for p in clean.strip("/").split("/") if p]
    if not parts:
        raise ValueError("Invalid Telegram link. Example: https://t.me/groupname or https://t.me/groupname/123")

    if parts[0] == "c":
        if len(parts) < 2 or not parts[1].isdigit():
            raise ValueError("Invalid private Telegram link. Example: https://t.me/c/1234567890/123")
        chat_id = int(f"-100{parts[1]}")
        topic_id = int(parts[2]) if len(parts) >= 3 and parts[2].isdigit() else query_topic
        return chat_id, topic_id, s

    if parts[0] in ("joinchat",) or parts[0].startswith("+"):
        raise ValueError("Invite links (+) are not supported directly. Join the group/channel first and paste its t.me/username or t.me/c/... link.")

    username = parts[0].lstrip("@")
    topic_id = int(parts[1]) if len(parts) >= 2 and parts[1].isdigit() else query_topic
    return username, topic_id, s


def _load_raw_config() -> dict:
    if CONFIG_ENC_FILE.exists():
        raw = vault_decrypt(CONFIG_ENC_FILE.read_bytes(), "config.json")
        return json.loads(raw.decode("utf-8"))
    if CONFIG_FILE.exists():
        cfg = json.loads(CONFIG_FILE.read_text(encoding="utf-8"))
        save_config(cfg)
        return cfg
    return {}


def save_config(cfg: dict) -> None:
    raw = json.dumps(cfg, ensure_ascii=False, indent=2).encode("utf-8")
    _atomic_write_secret(CONFIG_ENC_FILE, vault_encrypt(raw, "config.json"))
    _secure_unlink(CONFIG_FILE)


def load_config() -> dict:
    cfg = _load_raw_config()
    return {
        "api_id": cfg.get("api_id", ""),
        "api_hash": cfg.get("api_hash", ""),
        "phone": cfg.get("phone", ""),
        "phone_code_hash": cfg.get("phone_code_hash", ""),
        "chat": cfg.get("chat", DEFAULT_CHAT),
        "topic_id": int(cfg.get("topic_id") or DEFAULT_TOPIC_ID),
        "source_link": cfg.get("source_link", ""),
        "last_sync": cfg.get("last_sync", ""),
    }


def copy_media_rel(export_dir: Path, rel_path: str) -> str:
    if not rel_path:
        return ""
    src = export_dir / rel_path
    if not src.exists():
        return ""
    parts = Path(rel_path).parts
    if "photos" in parts:
        sub = Path("photos") / src.name
    elif "video_files" in parts:
        sub = Path("video_files") / src.name
    else:
        sub = Path("files") / src.name
    dst = MEDIA_DIR / sub
    dst.parent.mkdir(parents=True, exist_ok=True)
    if not dst.exists():
        shutil.copy2(src, dst)
    return str(dst)


def extract_reply_target(container: Tag) -> str | None:
    reply_div = container.find("div", class_="reply_to", recursive=False)
    if not reply_div:
        return None
    link = reply_div.find("a", href=True)
    if not link:
        return None
    m = re.search(r"go_to_message(\d+)", link["href"])
    return m.group(1) if m else None


def parse_export_body(export_dir: Path, body: Tag) -> dict:
    date_div = body.find("div", class_="date", recursive=False)
    time_text = date_div.get_text(strip=True) if date_div else ""
    full_date = date_div.get("title", "") if date_div else ""

    from_div = body.find("div", class_="from_name", recursive=False)
    from_name = ""
    fwd_date = ""
    if from_div:
        span_date = from_div.find("span", class_="date")
        if span_date:
            fwd_date = span_date.get_text(strip=True)
            span_date.extract()
        from_name = from_div.get_text(strip=True)

    reply_to = extract_reply_target(body)
    if reply_to == str(DEFAULT_TOPIC_ID):
        reply_to = None

    text_div = body.find("div", class_="text", recursive=False)
    plain_text = ""
    if text_div:
        for br in text_div.find_all("br"):
            br.replace_with("\n")
        plain_text = text_div.get_text().strip()

    media_items = []
    media_wrap = body.find("div", class_="media_wrap", recursive=False)
    if media_wrap:
        for a in media_wrap.find_all("a", class_="photo_wrap", recursive=False):
            img = a.find("img", class_="photo")
            full_path = copy_media_rel(export_dir, a.get("href", ""))
            thumb_path = copy_media_rel(export_dir, img.get("src", "")) if img else full_path
            media_items.append({"kind": "photo", "path": full_path, "thumb": thumb_path or full_path})
        for a in media_wrap.find_all("a", class_="video_file_wrap", recursive=False):
            img = a.find("img", class_="video_file")
            dur = a.find("div", class_="video_duration")
            full_path = copy_media_rel(export_dir, a.get("href", ""))
            thumb_path = copy_media_rel(export_dir, img.get("src", "")) if img else ""
            media_items.append({
                "kind": "video",
                "path": full_path,
                "thumb": thumb_path,
                "duration": dur.get_text(strip=True) if dur else "",
            })
        for mdiv in media_wrap.find_all("div", class_="media", recursive=False):
            title_el = mdiv.find("div", class_="title")
            desc_el = mdiv.find("div", class_="description")
            stat_el = mdiv.find("div", class_="status")
            media_items.append({
                "kind": "placeholder",
                "title": title_el.get_text(strip=True) if title_el else "Media",
                "description": desc_el.get_text(strip=True) if desc_el else "",
                "status": stat_el.get_text(strip=True) if stat_el else "",
            })

    reactions = []
    reactions_span = body.find("span", class_="reactions", recursive=False)
    if reactions_span:
        for r in reactions_span.find_all("span", class_="reaction", recursive=False):
            emoji_el = r.find("span", class_="emoji")
            emoji = emoji_el.get_text(strip=True) if emoji_el else ""
            reactors = [
                (u.get("title") or u.get_text(strip=True))
                for u in r.find_all("div", class_="initials")
                if (u.get("title") or u.get_text(strip=True))
            ]
            reactions.append({"emoji": emoji, "count": len(reactors) or 1})

    fwd_body = next(
        (d for d in body.find_all("div", class_="forwarded", recursive=False) if "body" in d.get("class", [])),
        None,
    )
    forwarded = parse_export_body(export_dir, fwd_body) if fwd_body else None

    return {
        "from_name": from_name,
        "time": time_text,
        "full_date": full_date,
        "fwd_date": fwd_date,
        "reply_to": reply_to,
        "plain_text": plain_text,
        "media": media_items,
        "reactions": reactions,
        "forwarded": forwarded,
    }


def cmd_seed(export_dir_str: str) -> dict:
    export_dir = Path(export_dir_str)
    html_path = export_dir / "messages.html"
    if not html_path.exists():
        return {"ok": False, "error": f"messages.html not found in {export_dir}"}

    soup = BeautifulSoup(html_path.read_text(encoding="utf-8"), "html.parser")
    messages = []
    last_sender = ""

    for msg_div in soup.find_all("div", class_="message"):
        classes = msg_div.get("class", [])
        raw_id = msg_div.get("id", "").replace("message", "")
        if "service" in classes:
            last_sender = ""
            continue
        if not raw_id.isdigit():
            continue
        joined = "joined" in classes
        body = msg_div.find("div", class_="body", recursive=False)
        if not body:
            continue
        parsed = parse_export_body(export_dir, body)
        if not joined:
            last_sender = parsed["from_name"] or last_sender
        elif not parsed["from_name"]:
            parsed["from_name"] = last_sender

        messages.append({
            "id": int(raw_id),
            "type": "message",
            **parsed,
        })

    DATA_DIR.mkdir(parents=True, exist_ok=True)
    save_json(MESSAGES_FILE, {
        "title": "To Do (For Dev)",
        "chat": DEFAULT_CHAT,
        "topic_id": DEFAULT_TOPIC_ID,
        "messages": messages,
    })
    write_todos_md()
    return {"ok": True, "seeded": len(messages)}


def _new_client(session_base: str | Path, api_id: int, api_hash: str) -> TelegramClient:
    pc_name = socket.gethostname() or "PC"
    os_name = platform.system() or "Linux"
    return TelegramClient(
        str(session_base),
        api_id,
        api_hash,
        device_model=f"{pc_name} {os_name} To Do",
        system_version=platform.release() or os_name,
        app_version="To Do TG 1.0",
    )


def _ensure_session_encrypted() -> None:
    """Migrate any legacy plaintext telethon.session into telethon.session.enc."""
    plain_session = Path(f"{SESSION_FILE}.session")
    if plain_session.exists() and not SESSION_ENC_FILE.exists():
        _atomic_write_secret(SESSION_ENC_FILE, vault_encrypt(plain_session.read_bytes(), "telethon.session"))
    for suffix in ("", ".session", ".session-journal"):
        p = Path(f"{SESSION_FILE}{suffix}")
        if p.exists() and SESSION_ENC_FILE.exists():
            _secure_unlink(p)


@asynccontextmanager
async def open_telethon_client(api_id: int | str | None = None, api_hash: str | None = None):
    """Decrypt telethon.session into RAM-backed tmpfs (/dev/shm), yield connected client, then re-encrypt and shred."""
    if api_id is None or api_hash is None:
        cfg = load_config()
        api_id = cfg["api_id"]
        api_hash = cfg["api_hash"]
    if not api_id or not api_hash or not str(api_id).isdigit():
        yield None
        return

    DATA_DIR.mkdir(parents=True, exist_ok=True)
    shm_root = "/dev/shm" if os.path.isdir("/dev/shm") and os.access("/dev/shm", os.W_OK) else None
    tmp_dir = Path(tempfile.mkdtemp(prefix="tg_sess_", dir=shm_root))
    os.chmod(tmp_dir, 0o700)
    tmp_base = tmp_dir / "telethon"
    tmp_session = tmp_dir / "telethon.session"
    plain_session = Path(f"{SESSION_FILE}.session")

    client: TelegramClient | None = None
    try:
        if SESSION_ENC_FILE.exists():
            tmp_session.write_bytes(vault_decrypt(SESSION_ENC_FILE.read_bytes(), "telethon.session"))
            os.chmod(tmp_session, 0o600)
        elif plain_session.exists():
            tmp_session.write_bytes(plain_session.read_bytes())
            os.chmod(tmp_session, 0o600)

        client = _new_client(tmp_base, int(api_id), api_hash)
        await client.connect()
        yield client
    finally:
        if client is not None:
            try:
                await client.disconnect()
            except Exception:
                pass
        if tmp_session.exists():
            try:
                _atomic_write_secret(SESSION_ENC_FILE, vault_encrypt(tmp_session.read_bytes(), "telethon.session"))
                for suffix in ("", ".session", ".session-journal"):
                    _secure_unlink(Path(f"{SESSION_FILE}{suffix}"))
            except Exception:
                pass
        for item in tmp_dir.iterdir():
            _secure_unlink(item)
        try:
            tmp_dir.rmdir()
        except Exception:
            pass


async def cmd_unlink() -> dict:
    async with open_telethon_client() as client:
        if client:
            try:
                if await client.is_user_authorized():
                    await client.log_out()
            except Exception:
                pass
    for suffix in ("", ".session", ".session-journal", ".session.enc"):
        _secure_unlink(Path(f"{SESSION_FILE}{suffix}"))
    _secure_unlink(CONFIG_FILE)
    _secure_unlink(CONFIG_ENC_FILE)
    return {"ok": True}


async def cmd_status() -> dict:
    cfg = load_config()
    _ensure_session_encrypted()
    authorized = False
    me_name = ""
    avatar_path = DATA_DIR / "chat_avatar.jpg"
    async with open_telethon_client() as client:
        if client:
            authorized = await client.is_user_authorized()
            if authorized:
                me = await client.get_me()
                me_name = getattr(me, "first_name", "") or getattr(me, "username", "Signed In")
                if cfg.get("chat") and not avatar_path.exists():
                    try:
                        entity = await client.get_entity(cfg["chat"])
                        await client.download_profile_photo(entity, file=str(avatar_path))
                    except Exception:
                        pass
    return {
        "ok": True,
        "has_credentials": bool(cfg["api_id"] and cfg["api_hash"]),
        "authorized": authorized,
        "me": me_name,
        "last_sync": cfg.get("last_sync", ""),
        "chat": cfg.get("chat", ""),
        "topic_id": cfg.get("topic_id", 0),
        "source_link": cfg.get("source_link", ""),
        "has_source": bool(cfg.get("chat")),
        "has_avatar": avatar_path.exists(),
    }


def cmd_set_source(link: str) -> dict:
    chat, topic_id, clean_link = parse_telegram_link(link)
    cfg = _load_raw_config()
    cfg["chat"] = chat
    cfg["topic_id"] = topic_id
    cfg["source_link"] = clean_link
    save_config(cfg)
    avatar_path = DATA_DIR / "chat_avatar.jpg"
    if avatar_path.exists():
        avatar_path.unlink()
    return {"ok": True, "chat": chat, "topic_id": topic_id, "source_link": clean_link}


async def cmd_send_code(api_id: str, api_hash: str, phone: str) -> dict:
    if not api_id.isdigit():
        return {"ok": False, "error": "API ID must be a numeric value."}
    if not api_hash or len(api_hash) < 10:
        return {"ok": False, "error": "Please enter a valid API Hash."}
    if not phone.startswith("+"):
        return {"ok": False, "error": "Phone number must include country code (e.g. +91...)."}

    DATA_DIR.mkdir(parents=True, exist_ok=True)
    cfg = load_config()
    cfg.update({"api_id": api_id, "api_hash": api_hash, "phone": phone})
    save_config(cfg)
    async with open_telethon_client(int(api_id), api_hash) as client:
        if not client:
            return {"ok": False, "error": "Could not initialize Telegram client."}
        try:
            if await client.is_user_authorized():
                return {"ok": True, "already_authorized": True}
            sent = await client.send_code_request(phone)
            cfg["phone_code_hash"] = sent.phone_code_hash
            save_config(cfg)
            return {"ok": True, "sent": True}
        except FloodWaitError as exc:
            return {"ok": False, "error": f"Rate limited by Telegram. Wait {exc.seconds}s."}
        except Exception as exc:
            return {"ok": False, "error": str(exc)}


async def cmd_verify(code: str, password: str) -> dict:
    cfg = load_config()
    async with open_telethon_client() as client:
        if not client:
            return {"ok": False, "error": "Missing API credentials"}
        try:
            try:
                if password and not code:
                    await client.sign_in(password=password)
                else:
                    await client.sign_in(phone=cfg["phone"], code=code, phone_code_hash=cfg["phone_code_hash"])
            except SessionPasswordNeededError:
                if password:
                    await client.sign_in(password=password)
                else:
                    return {"ok": False, "needs_2fa": True, "error": "2FA password required. Enter it below and click Verify again."}
            except Exception as first_exc:
                if password:
                    await client.sign_in(password=password)
                else:
                    raise first_exc
            return {"ok": True, "authorized": True}
        except Exception as exc:
            return {"ok": False, "error": str(exc)}


async def download_media_if_missing(client: TelegramClient, msg: Message) -> list[dict]:
    items = []
    if not msg.media:
        return items
    if isinstance(msg.media, MessageMediaPhoto):
        dst = MEDIA_DIR / "photos" / f"tg_{msg.id}.jpg"
        dst.parent.mkdir(parents=True, exist_ok=True)
        if not dst.exists():
            await client.download_media(msg, file=str(dst))
        items.append({"kind": "photo", "path": str(dst), "thumb": str(dst)})
    elif isinstance(msg.media, MessageMediaDocument) and msg.media.document:
        doc = msg.media.document
        mime = doc.mime_type or ""
        fname = f"tg_{msg.id}"
        duration_str = ""
        is_video = mime.startswith("video/")
        for attr in doc.attributes:
            if isinstance(attr, DocumentAttributeFilename) and attr.file_name:
                fname = f"tg_{msg.id}_{attr.file_name}"
            if isinstance(attr, DocumentAttributeVideo):
                is_video = True
                mins, secs = divmod(int(attr.duration or 0), 60)
                duration_str = f"{mins:02d}:{secs:02d}"
        if is_video:
            if not fname.endswith(".mp4"):
                fname += ".mp4"
            dst = MEDIA_DIR / "video_files" / fname
            dst.parent.mkdir(parents=True, exist_ok=True)
            if not dst.exists():
                await client.download_media(msg, file=str(dst))
            thumb_dst = MEDIA_DIR / "video_thumbs" / f"{fname}.jpg"
            thumb_dst.parent.mkdir(parents=True, exist_ok=True)
            if not thumb_dst.exists() and getattr(doc, "thumbs", None):
                try:
                    await client.download_media(msg, file=str(thumb_dst), thumb=-1)
                except Exception:
                    pass
            thumb_path = str(thumb_dst) if thumb_dst.exists() else ""
            items.append({"kind": "video", "path": str(dst), "thumb": thumb_path, "duration": duration_str})
        else:
            dst = MEDIA_DIR / "files" / fname
            dst.parent.mkdir(parents=True, exist_ok=True)
            if not dst.exists():
                await client.download_media(msg, file=str(dst))
            items.append({"kind": "file", "path": str(dst), "title": fname, "size": f"{round((doc.size or 0)/1024, 1)} KB"})
    return items


async def cmd_refresh() -> dict:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    lock_path = DATA_DIR / ".refresh.lock"
    lock_file = open(lock_path, "w", encoding="utf-8")
    try:
        try:
            fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return {"ok": False, "error": "Sync already in progress. Please wait."}

        cfg = load_config()
        if not cfg.get("chat"):
            return {"ok": False, "error": "No Telegram group, channel, or topic link set. Please paste one in Settings."}
        async with open_telethon_client() as client:
            if not client:
                return {"ok": False, "error": "Not configured. Click Connect Telegram first."}
            try:
                if not await client.is_user_authorized():
                    return {"ok": False, "error": "Not signed in. Click Connect Telegram first."}

                default_title = "To Do (For Dev)"
                payload = load_json(MESSAGES_FILE, {"title": default_title, "chat": cfg["chat"], "topic_id": cfg["topic_id"], "messages": []})
                archived = load_json(ARCHIVED_FILE, [])
                existing_ids = {m["id"] for m in payload["messages"] if isinstance(m.get("id"), int)}
                archived_ids = {m["id"] for m in archived if isinstance(m.get("id"), int)}
                max_id = max(existing_ids | archived_ids, default=cfg["topic_id"] or 0)

                entity = await client.get_entity(cfg["chat"])
                entity_title = getattr(entity, "title", None) or str(cfg["chat"])
                if not payload.get("title") or payload.get("title") == default_title:
                    payload["title"] = entity_title
                avatar_path = DATA_DIR / "chat_avatar.jpg"
                try:
                    await client.download_profile_photo(entity, file=str(avatar_path))
                except Exception:
                    pass
                new_msgs = []
                processed = 0
                iter_kwargs = {"min_id": max_id, "reverse": True}
                if cfg["topic_id"] > 0:
                    iter_kwargs["reply_to"] = cfg["topic_id"]
                async for msg in client.iter_messages(entity, **iter_kwargs):
                    if msg.id in existing_ids or msg.id in archived_ids:
                        continue
                    processed += 1
                    print(f"PROGRESS:Syncing message #{msg.id} ({processed} fetched)…", file=sys.stderr, flush=True)
                    sender = await msg.get_sender()
                    from_name = "Unknown"
                    if sender:
                        parts = [getattr(sender, "first_name", "") or "", getattr(sender, "last_name", "") or ""]
                        from_name = " ".join(p for p in parts if p).strip() or getattr(sender, "title", "") or getattr(sender, "username", "") or "Unknown"
                    local_dt = msg.date.astimezone() if msg.date else datetime.now()
                    reply_to = None
                    if msg.reply_to and getattr(msg.reply_to, "reply_to_msg_id", None):
                        rid = msg.reply_to.reply_to_msg_id
                        if rid != cfg["topic_id"]:
                            reply_to = str(rid)
                    media = await download_media_if_missing(client, msg)
                    reactions = []
                    if msg.reactions and msg.reactions.results:
                        for res in msg.reactions.results:
                            reactions.append({"emoji": getattr(res.reaction, "emoticon", None) or "👍", "count": res.count})

                    plain_text = (msg.message or "").strip()
                    forwarded = None
                    if msg.fwd_from:
                        fwd_name = msg.fwd_from.from_name or "Forwarded"
                        if msg.fwd_from.from_id:
                            try:
                                ent = await client.get_entity(msg.fwd_from.from_id)
                                parts = [getattr(ent, "first_name", "") or "", getattr(ent, "last_name", "") or ""]
                                fwd_name = " ".join(p for p in parts if p).strip() or getattr(ent, "title", "") or fwd_name
                            except Exception:
                                pass
                        forwarded = {
                            "from_name": fwd_name,
                            "fwd_date": msg.fwd_from.date.astimezone().strftime("%d.%m.%Y %H:%M:%S") if msg.fwd_from.date else "",
                            "plain_text": plain_text,
                            "media": media,
                            "reactions": [],
                        }
                        plain_text = ""
                        media = []

                    new_msgs.append({
                        "id": msg.id,
                        "type": "message",
                        "from_name": from_name,
                        "time": local_dt.strftime("%H:%M"),
                        "full_date": local_dt.strftime("%d.%m.%Y %H:%M:%S"),
                        "fwd_date": "",
                        "reply_to": reply_to,
                        "grouped_id": str(msg.grouped_id) if getattr(msg, "grouped_id", None) else None,
                        "plain_text": plain_text,
                        "media": media,
                        "reactions": reactions,
                        "forwarded": forwarded,
                    })

                # Also check existing messages for edits, reactions, or deletions on Telegram
                updated = 0
                deleted_ids: set[int] = set()
                msg_by_id = {m["id"]: m for m in payload["messages"] if isinstance(m.get("id"), int)}
                existing_id_list = list(msg_by_id.keys())
                for i in range(0, len(existing_id_list), 100):
                    batch_ids = existing_id_list[i:i + 100]
                    print(f"PROGRESS:Checking edits ({min(i + len(batch_ids), len(existing_id_list))}/{len(existing_id_list)})…", file=sys.stderr, flush=True)
                    fetched = await client.get_messages(entity, ids=batch_ids)
                    if len(fetched) == len(batch_ids):
                        for req_id, msg in zip(batch_ids, fetched):
                            if msg is None or getattr(msg, "deleted", False):
                                deleted_ids.add(req_id)
                    for msg in fetched:
                        if msg is None or getattr(msg, "deleted", False):
                            continue
                        stored = msg_by_id.get(msg.id)
                        if not stored:
                            continue

                        new_reactions = []
                        if msg.reactions and msg.reactions.results:
                            for res in msg.reactions.results:
                                new_reactions.append({"emoji": getattr(res.reaction, "emoticon", None) or "👍", "count": res.count})

                        raw_text = (msg.message or "").strip()
                        changed = False
                        if stored.get("forwarded") is not None and msg.fwd_from:
                            if stored["forwarded"].get("plain_text", "") != raw_text:
                                stored["forwarded"]["plain_text"] = raw_text
                                changed = True
                        else:
                            if stored.get("plain_text", "") != raw_text:
                                stored["plain_text"] = raw_text
                                changed = True

                        if stored.get("reactions", []) != new_reactions:
                            stored["reactions"] = new_reactions
                            changed = True

                        if changed:
                            updated += 1

                deleted = len(deleted_ids)
                if deleted > 0:
                    payload["messages"] = [m for m in payload["messages"] if m.get("id") not in deleted_ids]

                if new_msgs or updated > 0 or deleted > 0:
                    payload["messages"].extend(new_msgs)
                    save_json(MESSAGES_FILE, payload)
                    write_todos_md()

                cfg["last_sync"] = datetime.now().strftime("%d %B %Y\n%-I:%M %p")
                save_config(cfg)
                return {"ok": True, "added": len(new_msgs), "updated": updated, "deleted": deleted, "total": len(payload["messages"]), "last_sync": cfg["last_sync"]}
            except FloodWaitError as exc:
                return {"ok": False, "error": f"Rate limited by Telegram. Please wait {exc.seconds}s."}
            except Exception as exc:
                return {"ok": False, "error": str(exc)}
    finally:
        lock_file.close()


async def cmd_delete(ids: list[int], archive_locally: bool, delete_remote: bool) -> dict:
    cfg = load_config()
    if delete_remote:
        async with open_telethon_client() as client:
            if not client or not await client.is_user_authorized():
                return {"ok": False, "error": "Sign in to Telegram first to delete messages remotely."}
            try:
                entity = await client.get_entity(cfg["chat"])
                await client.delete_messages(entity, ids)
            except Exception as exc:
                return {"ok": False, "error": str(exc)}

    payload = load_json(MESSAGES_FILE, {"title": "To Do (For Dev)", "messages": []})
    archived = load_json(ARCHIVED_FILE, [])
    id_set = set(ids)
    kept = []
    for m in payload["messages"]:
        if m.get("id") in id_set:
            if archive_locally:
                archived.append({**m, "archived_at": datetime.now().strftime("%d.%m.%Y %H:%M")})
        else:
            kept.append(m)
    payload["messages"] = kept
    save_json(MESSAGES_FILE, payload)
    if archive_locally:
        save_json(ARCHIVED_FILE, archived)
    write_todos_md()
    return {"ok": True, "deleted": len(ids), "remaining": len(kept)}


def main() -> None:
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_seed = sub.add_parser("seed")
    p_seed.add_argument("--export-dir", default=str(DEFAULT_EXPORT))

    sub.add_parser("status")
    sub.add_parser("unlink")

    p_code = sub.add_parser("send-code")
    p_code.add_argument("--api-id", required=True)
    p_code.add_argument("--api-hash", required=True)
    p_code.add_argument("--phone", required=True)

    p_ver = sub.add_parser("verify")
    p_ver.add_argument("--code", default="")
    p_ver.add_argument("--password", default="")

    sub.add_parser("refresh")

    p_del = sub.add_parser("delete")
    p_del.add_argument("--ids", required=True, help="Comma-separated message IDs")
    p_del.add_argument("--archive", action="store_true")
    p_del.add_argument("--remote", action="store_true")

    sub.add_parser("export-md")

    p_src = sub.add_parser("set-source")
    p_src.add_argument("--link", required=True)

    p_esec = sub.add_parser("encrypt-secret")
    p_esec.add_argument("--purpose", default="gemini_api_key")

    p_dsec = sub.add_parser("decrypt-secret")
    p_dsec.add_argument("--purpose", default="gemini_api_key")

    sub.add_parser("encrypt-vault")

    args = parser.parse_args()
    try:
        if args.cmd == "seed":
            res = cmd_seed(args.export_dir)
        elif args.cmd == "status":
            res = asyncio.run(cmd_status())
        elif args.cmd == "unlink":
            res = asyncio.run(cmd_unlink())
        elif args.cmd == "send-code":
            res = asyncio.run(cmd_send_code(args.api_id, args.api_hash, args.phone))
        elif args.cmd == "verify":
            res = asyncio.run(cmd_verify(args.code, args.password))
        elif args.cmd == "refresh":
            res = asyncio.run(cmd_refresh())
        elif args.cmd == "delete":
            id_list = [int(x) for x in args.ids.split(",") if x.strip().isdigit()]
            res = asyncio.run(cmd_delete(id_list, args.archive, args.remote))
        elif args.cmd == "export-md":
            res = {"ok": True, "path": write_todos_md()}
        elif args.cmd == "set-source":
            res = cmd_set_source(args.link)
        elif args.cmd == "encrypt-secret":
            secret = os.environ.get("MY_TG_SECRET_INPUT")
            if secret is None:
                secret = sys.stdin.read()
            res = {"ok": True, "token": encrypt_secret_str(secret, args.purpose)}
        elif args.cmd == "decrypt-secret":
            token = os.environ.get("MY_TG_SECRET_INPUT")
            if token is None:
                token = sys.stdin.read()
            res = {"ok": True, "secret": decrypt_secret_str(token, args.purpose)}
        elif args.cmd == "encrypt-vault":
            load_config()
            _ensure_session_encrypted()
            res = {
                "ok": True,
                "config_encrypted": CONFIG_ENC_FILE.exists(),
                "session_encrypted": SESSION_ENC_FILE.exists(),
            }
        else:
            res = {"ok": False, "error": "Unknown command"}
    except Exception as exc:
        res = {"ok": False, "error": str(exc)}

    print(json.dumps(res, ensure_ascii=False))


if __name__ == "__main__":
    main()
