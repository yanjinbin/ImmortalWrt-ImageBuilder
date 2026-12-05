from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SAUTH_DEFAULTS = ROOT / "files/etc/uci-defaults/98-luci-sauth.sh"

# Minimal `uci` stand-in: get/set/commit against a flat key=value state file.
UCI_STUB = r"""#!/bin/sh
STATE="$STUB_STATE"
KEYOF() { echo "$1" | tr './' '__'; }
LOOKUP() {
	name=$(KEYOF "$1")
	value=
	while IFS= read -r line; do
		[ "${line%%=*}" = "$name" ] && value=${line#*=}
	done < "$STATE"
	printf '%s' "$value"
}
case "$1" in
	-q)
		shift
		[ "$1" = "get" ] || exit 0
		value=$(LOOKUP "$2")
		[ -n "$value" ] && { printf '%s\n' "$value"; exit 0; }
		exit 1
		;;
	get)
		value=$(LOOKUP "$2")
		[ -n "$value" ] || exit 1
		printf '%s\n' "$value"
		;;
	set)
		key=$(KEYOF "${2%%=*}")
		val=${2#*=}
		printf '%s=%s\n' "$key" "$val" >> "$STATE"
		;;
esac
exit 0
"""


class LuCiSauthPresetTest(unittest.TestCase):
    """cookie_days and sessiontime must stay aligned.

    A cookie that outlives the rpcd session sends a stale sysauth sid on every
    request, which bounces the browser back to the login page.
    """

    def run_defaults(self, login_days=None, cookie_days=None):
        script = SAUTH_DEFAULTS.read_text(encoding="utf-8")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "etc").mkdir()
            if login_days is not None:
                (root / "etc/luci-login-days").write_text(f"{login_days}\n")
            state = root / "state"
            state.write_text(
                "luci_sauth=internal\n"
                + (f"luci_sauth_cookie_days={cookie_days}\n" if cookie_days else "")
            )
            stub = root / "uci"
            stub.write_text(UCI_STUB)
            stub.chmod(0o755)
            # Run the real script with /etc/luci-login-days pointed at the fixture.
            sandboxed = script.replace("/etc/luci-login-days", str(root / "etc/luci-login-days"))
            result = subprocess.run(
                ["sh", "-c", sandboxed],
                env={"PATH": f"{root}:/usr/bin:/bin", "STUB_STATE": str(state)},
                cwd=root,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            values = {}
            for line in state.read_text().splitlines():
                key, _, val = line.partition("=")
                values[key] = val
            return values

    def test_default_login_days_align_cookie_and_session(self):
        values = self.run_defaults()
        self.assertEqual(values.get("luci_sauth_cookie_days"), "365")
        self.assertEqual(values.get("luci_sauth_sessiontime"), "31536000")

    def test_custom_login_days_scale_sessiontime(self):
        values = self.run_defaults(login_days="30")
        self.assertEqual(values.get("luci_sauth_sessiontime"), str(30 * 86400))

    def test_existing_cookie_days_is_preserved(self):
        values = self.run_defaults(login_days="90", cookie_days="200")
        self.assertEqual(values.get("luci_sauth_cookie_days"), "200")
        self.assertEqual(values.get("luci_sauth_sessiontime"), str(90 * 86400))

    def test_invalid_login_days_falls_back_to_365(self):
        values = self.run_defaults(login_days="abc")
        self.assertEqual(values.get("luci_sauth_sessiontime"), str(365 * 86400))

    def test_sessiontime_follows_login_days_not_a_fixed_value(self):
        script = SAUTH_DEFAULTS.read_text(encoding="utf-8")
        self.assertIn('sessiontime="$((login_days * 86400))"', script)
