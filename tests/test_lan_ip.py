import json
import os
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest


ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github/workflows/build-rockchip-25.12.x.yml"
CUSTOM_DEFAULTS = ROOT / "files/etc/uci-defaults/99-custom.sh"


def validate(ip):
    """Run the workflow's Validate LAN IP step against a fake event payload."""
    source = WORKFLOW.read_text(encoding="utf-8")
    script = source.split("      - name: Validate LAN IP\n        run: |\n", 1)[1]
    script = textwrap.dedent(script.split("\n      - name:", 1)[0])
    with tempfile.TemporaryDirectory() as directory:
        event = Path(directory) / "event.json"
        event.write_text(json.dumps({"inputs": {"custom_router_ip": ip}}))
        return subprocess.run(
            ["bash", "-e", "-c", script],
            env={**os.environ, "GITHUB_EVENT_PATH": str(event)},
            capture_output=True,
            text=True,
        )


class LanIpValidationTest(unittest.TestCase):
    def test_form_accepts_free_text(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        block = workflow.split("      custom_router_ip:\n", 1)[1].split(
            "\n      mihomo_version:", 1)[0]
        # 自由输入意味着不能是 choice，也不能把可选值写死。
        self.assertNotIn("type: choice", block)
        self.assertNotIn("options:", block)
        self.assertIn('default: "192.168.1.1"', block)

    def test_accepts_private_usable_addresses(self):
        for ip in ("192.168.1.1", "10.0.0.1", "172.16.5.1", "172.31.255.254",
                   "192.168.100.1", "10.255.254.3"):
            with self.subTest(ip=ip):
                result = validate(ip)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_rejects_malformed_input(self):
        for ip in ("", "abc", "192.168.1", "192.168.1.1.1",
                   "192.168.1.256", "192.168.01.1", "192.168..1",
                   "192.168.1.", ".192.168.1.1", "192.168.1.-1",
                   "192.168.1.1/24", " 192.168.1.1"):
            with self.subTest(ip=ip):
                self.assertNotEqual(validate(ip).returncode, 0,
                                    "expected %r to be rejected" % ip)

    def test_rejects_public_and_reserved_ranges(self):
        for ip in ("8.8.8.8", "1.1.1.1", "127.0.0.1", "169.254.1.1",
                   "172.15.1.1", "172.32.1.1", "11.0.0.1"):
            with self.subTest(ip=ip):
                self.assertNotEqual(validate(ip).returncode, 0,
                                    "expected %r to be rejected" % ip)

    def test_rejects_network_and_broadcast_host_bits(self):
        for ip in ("192.168.1.0", "192.168.1.255"):
            with self.subTest(ip=ip):
                self.assertNotEqual(validate(ip).returncode, 0,
                                    "expected %r to be rejected" % ip)


class LanIpBootFallbackTest(unittest.TestCase):
    """The boot script re-checks the address and falls back on garbage."""

    def apply(self, content):
        source = CUSTOM_DEFAULTS.read_text(encoding="utf-8")
        snippet = source.split('    IP_VALUE_FILE="/etc/config/custom_router_ip.txt"\n', 1)[1]
        snippet = snippet.split("\n    # PPPoE设置", 1)[0]
        with tempfile.TemporaryDirectory() as tmp:
            ipfile = Path(tmp) / "custom_router_ip.txt"
            if content is not None:
                ipfile.write_text(content + "\n")
            script = (
                'uci() { printf "%s\\n" "$*"; };\n'
                'LOGFILE=/dev/null;\n'
                f'IP_VALUE_FILE="{ipfile}";\n'
            ) + textwrap.dedent(snippet)
            return subprocess.run(
                ["sh", "-e", "-c", script],
                capture_output=True, text=True, check=True,
            ).stdout

    def test_valid_address_is_applied(self):
        self.assertIn("set network.lan.ipaddr=192.168.100.1",
                      self.apply("192.168.100.1"))

    def test_missing_file_falls_back_to_default(self):
        self.assertIn("set network.lan.ipaddr=192.168.1.1", self.apply(None))

    def test_garbage_falls_back_to_default(self):
        for content in ("not-an-ip", "192.168.1.256", "8.8.8.8", "", "192.168.1.0"):
            with self.subTest(content=content):
                commands = self.apply(content)
                self.assertIn("set network.lan.ipaddr=192.168.1.1", commands)
                if content:
                    self.assertNotIn("set network.lan.ipaddr=%s\n" % content, commands)
