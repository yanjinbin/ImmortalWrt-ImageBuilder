from pathlib import Path
import os
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
LANG_DEFAULTS = ROOT / "files/etc/uci-defaults/99-luci-lang.sh"
WORKFLOW = ROOT / ".github/workflows/build-rockchip-25.12.x.yml"


class LuCiDefaultLanguageTest(unittest.TestCase):
    """Default LuCI language is Simplified Chinese, unless the user chose one."""

    def run_script(self, current=None, has_pack=True):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            i18n = root / "i18n"
            i18n.mkdir()
            if has_pack:
                (i18n / "base.zh-cn.lmo").write_text("catalog")
            log = root / "uci.log"
            stub = root / "uci"
            stub.write_text(
                "#!/bin/sh\n"
                f'LOG="{log}"\n'
                'echo "$*" >> "$LOG"\n'
                'case "$1" in\n'
                '  -q) shift; [ "$1" = get ] || exit 0; [ -n "$STATE_LANG" ] || exit 1; echo "$STATE_LANG" ;;\n'
                '  get) [ -n "$STATE_LANG" ] || exit 1; echo "$STATE_LANG" ;;\n'
                'esac\n'
                'exit 0\n'
            )
            stub.chmod(0o755)
            script = LANG_DEFAULTS.read_text(encoding="utf-8").replace(
                'I18N_DIR="/usr/lib/lua/luci/i18n"', f'I18N_DIR="{i18n}"')
            env = {"PATH": f"{root}:/usr/bin:/bin"}
            if current is not None:
                env["STATE_LANG"] = current
            result = subprocess.run(["sh", "-c", script], env=env,
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            applied = []
            if log.exists():
                applied = [l for l in log.read_text().splitlines() if l.startswith("set ")]
            return applied

    def test_sets_zh_cn_when_language_is_unset(self):
        self.assertIn("set luci.main.lang=zh_cn", self.run_script(None))

    def test_replaces_auto(self):
        self.assertIn("set luci.main.lang=zh_cn", self.run_script("auto"))

    def test_keeps_an_explicit_user_choice(self):
        for choice in ("en", "zh_tw", "de"):
            with self.subTest(choice=choice):
                self.assertEqual([], self.run_script(choice))

    def test_skips_when_language_pack_is_missing(self):
        self.assertEqual([], self.run_script(None, has_pack=False))

    def test_script_is_executable(self):
        self.assertTrue(os.access(LANG_DEFAULTS, os.X_OK))

    def test_build_fails_without_the_chinese_language_pack(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("luci-i18n-base-zh-cn - ", workflow)
        self.assertIn("默认中文会回退成英文", workflow)

    def test_runs_after_immortalwrts_default_settings(self):
        # /etc/init.d/boot applies uci-defaults in `ls` order. ImmortalWrt's own
        # 99-default-settings sets luci.main.lang="auto" unconditionally, so a
        # lower-sorting name gets overwritten and the box boots as auto.
        self.assertEqual(LANG_DEFAULTS.name, "99-luci-lang.sh")
        order = sorted(["99-default-settings", LANG_DEFAULTS.name])
        self.assertEqual(order, ["99-default-settings", "99-luci-lang.sh"])


if __name__ == "__main__":
    unittest.main()
