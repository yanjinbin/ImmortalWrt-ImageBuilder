from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
BUILD_SCRIPT = ROOT / "rockchip/build25.sh"
WORKFLOW = ROOT / ".github/workflows/build-rockchip-25.12.x.yml"
NIKKI_DEFAULTS = ROOT / "files/etc/uci-defaults/98-nikki.sh"
RUNTIME_DEFAULTS = ROOT / "files/etc/uci-defaults/99-custom.sh"
GEOX_HELPER = ROOT / "shell/nikki-geox.sh"
SYSCTL_DEFAULTS = ROOT / "files/etc/uci-defaults/97-sysctl-network.sh"


class NikkiPresetTest(unittest.TestCase):
    """Subscription URL comes from a repository secret, never from the repo."""

    def setUp(self):
        self.build = BUILD_SCRIPT.read_text(encoding="utf-8")
        self.workflow = WORKFLOW.read_text(encoding="utf-8")

    def test_build_writes_the_url_only_when_provided(self):
        self.assertIn('if [ -n "${NIKKI_SUBSCRIPTION_URL:-}" ]; then', self.build)
        self.assertIn("/files/etc/nikki-subscription-url", self.build)
        self.assertIn("chmod 600 /home/build/immortalwrt/files/etc/nikki-subscription-url", self.build)

    def test_workflow_passes_the_secret_only_behind_an_opt_in(self):
        # Releases are public, so the token must stay opt-in and default off.
        self.assertIn(
            "NIKKI_SUBSCRIPTION_URL: ${{ vars.SUBSCRIPTION_BAKE_TOKEN == 'yes' "
            "&& secrets.NIKKI_SUBSCRIPTION_URL || '' }}",
            self.workflow,
        )
        self.assertIn('-e NIKKI_SUBSCRIPTION_URL="${NIKKI_SUBSCRIPTION_URL}"', self.workflow)

    def test_release_is_public(self):
        # Safe because the token is no longer baked in by default.
        self.assertIn("draft: false", self.workflow)
        self.assertNotIn("draft: true", self.workflow)

    def test_no_subscription_url_is_committed(self):
        # The bearer token must not live in the repository.
        for path in (BUILD_SCRIPT, WORKFLOW, NIKKI_DEFAULTS):
            self.assertNotIn("9fCMOiOOWX8APgRyWSbSVf", path.read_text(encoding="utf-8"))

    def test_uci_defaults_registers_subscription_and_enables_service(self):
        script = NIKKI_DEFAULTS.read_text(encoding="utf-8")
        for fragment in (
            'uci set "nikki.${section}.url=$SUB_URL"',
            'uci set "nikki.${section}.prefer=remote"',
            "uci set nikki.config.enabled='1'",
            "uci set nikki.config.start_delay='30'",
            "/etc/init.d/nikki enable",
        ):
            self.assertIn(fragment, script)


class NikkiPresetBehaviourTest(unittest.TestCase):
    def run_script(self, url=None):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sub_file = root / "etc/nikki-subscription-url"
            sub_file.parent.mkdir(parents=True, exist_ok=True)
            if url is not None:
                sub_file.write_text(url + "\n")
            init = root / "etc/init.d/nikki"
            init.parent.mkdir(parents=True, exist_ok=True)
            init.write_text("#!/bin/sh\necho ENABLED\n")
            init.chmod(0o755)

            script = (NIKKI_DEFAULTS.read_text(encoding="utf-8")
                      .replace("/etc/nikki-subscription-url", str(sub_file))
                      .replace("/etc/init.d/nikki", str(init))
                      .replace("/etc/config/uci-defaults-log.txt", str(root / "log.txt")))
            runner = root / "run.sh"
            runner.write_text(
                'uci() { case "$1" in -q) return 0 ;; esac; echo "uci $*"; }\n' + script)
            out = subprocess.check_output(["sh", str(runner)], text=True, stderr=subprocess.STDOUT)
            return out, sub_file

    def test_subscription_is_written_to_uci_and_file_removed(self):
        out, sub_file = self.run_script("https://example.test/sub?token=x&dns=split")
        self.assertIn("uci set nikki.uci add nikki subscription.url=https://example.test/sub?token=x&dns=split", out)
        self.assertIn("uci set nikki.config.enabled=1", out)
        self.assertFalse(sub_file.exists())

    def test_service_is_enabled_without_a_url(self):
        out, sub_file = self.run_script(None)
        self.assertIn("uci set nikki.config.enabled=1", out)
        self.assertNotIn("nikki.subscription.url", out)


class GeoxBundleTest(unittest.TestCase):
    """Baked geox data must come from the latest release, verified and not stale."""

    def setUp(self):
        self.build = BUILD_SCRIPT.read_text(encoding="utf-8")
        self.helper = GEOX_HELPER.read_text(encoding="utf-8")
        self.runtime = RUNTIME_DEFAULTS.read_text(encoding="utf-8")

    def test_build_delegates_to_the_helper(self):
        self.assertIn("source shell/nikki-geox.sh", self.build)
        self.assertIn("bake_nikki_geox /home/build/immortalwrt/files", self.build)
        self.assertIn("GEOX_DAT_TAG=", self.build)
        geox_section = self.build.split("内置 geox 数据集")[1].split("内置 zashboard")[0]
        self.assertNotIn("releases/latest/download/", geox_section)

    def test_every_dataset_comes_from_a_latest_release(self):
        for repo, name in (
            ("Loyalsoldier/v2ray-rules-dat", "geoip.dat"),
            ("Loyalsoldier/v2ray-rules-dat", "geosite.dat"),
            ("Loyalsoldier/geoip", "Country.mmdb"),
            ("Loyalsoldier/geoip", "Country-asn.mmdb"),
        ):
            self.assertIn(f'geox_download "$' + ('dat_repo" ' if 'v2ray' in repo else 'mmdb_repo" ') + f'{name} ', self.helper)
        # raw 分支没有版本标记, 不能再用
        self.assertNotIn("raw.githubusercontent.com", self.helper)

    def test_downloads_are_checksum_verified(self):
        self.assertIn('.sha256sum"', self.helper)
        self.assertIn('sha256sum "$dst"', self.helper)
        self.assertIn("校验和不匹配", self.helper)

    def test_release_tag_is_parsed_from_redirect(self):
        # 不调 GitHub API, 避免 rate limit
        self.assertNotIn("api.github.com", self.helper)
        self.assertIn("/releases/download/", self.helper)

    def test_stale_data_stops_the_build(self):
        self.assertIn("GEOX_MAX_AGE_HOURS:-168", self.helper)
        self.assertIn("GEOX_ALLOW_STALE", self.helper)
        self.assertIn("上游可能停更", self.helper)

    def test_runtime_urls_match_the_baked_datasets(self):
        self.assertIn("/releases/latest/download/Country.mmdb", self.runtime)
        self.assertIn("/releases/latest/download/Country-asn.mmdb", self.runtime)
        self.assertNotIn("raw.githubusercontent.com", self.runtime)


class PacketSteeringTest(unittest.TestCase):
    def test_rps_is_enabled_at_first_boot(self):
        source = SYSCTL_DEFAULTS.read_text(encoding="utf-8")
        self.assertIn("uci set network.globals.packet_steering='1'", source)
        self.assertIn("uci set network.globals.steering_flows='16384'", source)


if __name__ == "__main__":
    unittest.main()
