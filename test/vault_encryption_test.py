import json
import os
import tempfile
import unittest
from pathlib import Path

from cryptography.exceptions import InvalidTag

import telethon_bridge as tb


class VaultEncryptionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.orig_data_dir = tb.DATA_DIR
        self.orig_cfg = tb.CONFIG_FILE
        self.orig_cfg_enc = tb.CONFIG_ENC_FILE
        self.orig_sess = tb.SESSION_FILE
        self.orig_sess_enc = tb.SESSION_ENC_FILE
        self.orig_cached_key = tb._CACHED_MASTER_KEY

        tb.DATA_DIR = self.root / "data"
        tb.DATA_DIR.mkdir(parents=True, exist_ok=True)
        tb.CONFIG_FILE = tb.DATA_DIR / "config.json"
        tb.CONFIG_ENC_FILE = tb.DATA_DIR / "config.json.enc"
        tb.SESSION_FILE = tb.DATA_DIR / "telethon"
        tb.SESSION_ENC_FILE = tb.DATA_DIR / "telethon.session.enc"
        tb._CACHED_MASTER_KEY = os.urandom(32)

    def tearDown(self) -> None:
        tb.DATA_DIR = self.orig_data_dir
        tb.CONFIG_FILE = self.orig_cfg
        tb.CONFIG_ENC_FILE = self.orig_cfg_enc
        tb.SESSION_FILE = self.orig_sess
        tb.SESSION_ENC_FILE = self.orig_sess_enc
        tb._CACHED_MASTER_KEY = self.orig_cached_key
        self.tmp.cleanup()

    def test_encrypt_decrypt_roundtrip_and_tamper_detection(self) -> None:
        secret = b'{"api_id": "12345", "api_hash": "abcdef123456"}'
        blob = tb.vault_encrypt(secret, "config.json")
        self.assertTrue(blob.startswith(tb.VAULT_MAGIC))
        self.assertEqual(tb.vault_decrypt(blob, "config.json"), secret)

        # Wrong purpose (AAD mismatch) must fail
        with self.assertRaises(InvalidTag):
            tb.vault_decrypt(blob, "telethon.session")

        # Tampered ciphertext must fail
        tampered = bytearray(blob)
        tampered[-1] ^= 0xFF
        with self.assertRaises(InvalidTag):
            tb.vault_decrypt(bytes(tampered), "config.json")

    def test_save_and_load_config_encrypted_only(self) -> None:
        tb.save_config({"api_id": "99999", "api_hash": "hash_value_12345", "phone": "+1234567890"})
        self.assertTrue(tb.CONFIG_ENC_FILE.exists())
        self.assertFalse(tb.CONFIG_FILE.exists())
        raw = tb.CONFIG_ENC_FILE.read_bytes()
        self.assertNotIn(b"hash_value_12345", raw)

        loaded = tb.load_config()
        self.assertEqual(loaded["api_id"], "99999")
        self.assertEqual(loaded["api_hash"], "hash_value_12345")

    def test_legacy_plaintext_config_auto_migrates(self) -> None:
        tb.CONFIG_FILE.write_text(json.dumps({"api_id": "777", "api_hash": "legacy_secret_hash"}), encoding="utf-8")
        loaded = tb.load_config()
        self.assertEqual(loaded["api_id"], "777")
        self.assertTrue(tb.CONFIG_ENC_FILE.exists())
        self.assertFalse(tb.CONFIG_FILE.exists())

    def test_secret_string_roundtrip(self) -> None:
        tok = tb.encrypt_secret_str("AIzaSyTestKey123", "gemini_api_key")
        self.assertTrue(tok.startswith("v1:"))
        self.assertNotIn("AIzaSyTestKey123", tok)
        self.assertEqual(tb.decrypt_secret_str(tok, "gemini_api_key"), "AIzaSyTestKey123")


if __name__ == "__main__":
    unittest.main()
