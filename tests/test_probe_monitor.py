import json
import os
from pathlib import Path
import shutil
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[1]

UCI_DEFAULTS = ROOT / "files/etc/uci-defaults/98-probe.sh"
RPCD_SCRIPT = ROOT / "files/usr/libexec/rpcd/luci.probe"
ACL_FILE = ROOT / "files/usr/share/rpcd/acl.d/luci-app-probe.json"
MENU_FILE = ROOT / "files/usr/share/luci/menu.d/luci-app-probe.json"
VIEW_FILE = ROOT / "files/www/luci-static/resources/view/probe/monitor.js"

DEFAULT_URL = "https://cf-server-monitor.yanjinbin.workers.dev/"


class ProbeMonitorTest(unittest.TestCase):
    def test_required_files_exist_with_expected_permissions(self):
        for path in (UCI_DEFAULTS, RPCD_SCRIPT, ACL_FILE, MENU_FILE, VIEW_FILE):
            self.assertTrue(path.exists(), f"Missing {path}")
        self.assertTrue(os.access(UCI_DEFAULTS, os.X_OK), "98-probe.sh must be executable")
        self.assertTrue(os.access(RPCD_SCRIPT, os.X_OK), "luci.probe rpcd script must be executable")

    def test_uci_defaults_initializes_probe_without_static_etc_config(self):
        # custom/ is bind-mounted over files/etc/config during Rockchip docker builds,
        # so default /etc/config/probe must be initialized via uci-defaults.
        self.assertFalse((ROOT / "files/etc/config/probe").exists())
        src = UCI_DEFAULTS.read_text(encoding="utf-8")
        self.assertIn("uci set probe.global='probe'", src)
        self.assertIn(DEFAULT_URL, src)
        self.assertIn("probe.global.hide_bar", src)
        self.assertIn("uci commit probe", src)

    def test_menu_is_sibling_under_admin_with_emoji_title(self):
        menu = json.loads(MENU_FILE.read_text(encoding="utf-8"))
        self.assertIn("admin/probe", menu)
        entry = menu["admin/probe"]
        self.assertEqual(entry["title"], "📡 探针监控")
        self.assertEqual(entry["order"], 3)
        self.assertEqual(entry["action"], {"type": "view", "path": "probe/monitor"})
        self.assertEqual(entry["depends"]["acl"], ["luci-app-probe"])
        self.assertEqual(entry["depends"]["uci"], {"probe": True})

    def test_acl_grants_probe_uci_and_ubus(self):
        acl = json.loads(ACL_FILE.read_text(encoding="utf-8"))
        self.assertIn("luci-app-probe", acl)
        rule = acl["luci-app-probe"]
        self.assertEqual(rule["read"]["ubus"]["luci.probe"], ["check"])
        self.assertEqual(rule["write"]["ubus"]["luci.probe"], ["set_config"])
        self.assertEqual(rule["read"]["uci"], ["probe"])
        self.assertEqual(rule["write"]["uci"], ["probe"])

    def test_view_handles_security_policies_hide_bar_and_layout(self):
        src = VIEW_FILE.read_text(encoding="utf-8")
        self.assertIn(DEFAULT_URL, src)
        self.assertIn("parseSafeUrl", src)
        self.assertIn("Mixed Content", src)
        self.assertIn("X-Frame-Options", src)
        self.assertIn("frame-ancestors", src)
        self.assertIn("'referrerpolicy': 'no-referrer'", src)
        self.assertIn("hide_bar", src)
        self.assertIn('body[data-page="admin-probe"] .vt-main { max-width: none;', src)
        self.assertIn("probe-topbar-toggle", src)

    def test_rpcd_validates_urls_and_parses_framing_headers(self):
        src = RPCD_SCRIPT.read_text(encoding="utf-8")
        self.assertIn("isValidHttpUrl", src)
        self.assertIn("x-frame-options", src)
        self.assertIn("frame-ancestors", src)
        self.assertIn("hide_bar", src)
        self.assertIn("c.commit('probe')", src)

    def test_view_js_syntax_if_node_available(self):
        node = shutil.which("node")
        if not node:
            self.skipTest("node is not installed")
        proc = subprocess.run([node, "--check", str(VIEW_FILE)], capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0, proc.stderr)


if __name__ == "__main__":
    unittest.main()
