from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github/workflows/build-rockchip-25.12.x.yml"


class ReleaseNotesFactsTest(unittest.TestCase):
    """Release notes must describe what was built, not what was requested."""

    def setUp(self):
        self.workflow = WORKFLOW.read_text(encoding="utf-8")
        body = self.workflow.split(
            "      - name: 生成动态 Release 说明\n        run: |\n", 1)[1]
        self.body = body.split("\n      # 发布为正式 Release", 1)[0]

    def test_prebuilt_sources_are_not_echoed_from_inputs(self):
        # env.UNIWRT_VERSION is literally "latest"; echoing it made the notes
        # claim a version that was not built.
        for variable in ("NIKKI_VERSION", "THEME_CARBON_VERSION",
                         "THEME_VANTAGE_VERSION", "THEME_FLCLASH_VERSION"):
            with self.subTest(variable=variable):
                self.assertNotIn("${{ env.%s }}" % variable, self.body)

    def test_notes_print_the_resolved_tags(self):
        self.assertIn("$NIKKI_TAG", self.body)
        self.assertIn("$THEME_CARBON_TAG", self.body)
        self.assertIn("$THEME_VANTAGE_TAG", self.body)
        self.assertIn("$THEME_FLCLASH_TAG", self.body)
        # Tags are captured from the downloaded release, not from the inputs.
        self.assertIn("NIKKI_TAG=\"$(cat /tmp/nikki.tar.gz.tag", self.workflow)

    def test_uugamebooster_version_is_derived_from_the_apk(self):
        # The notes hardcoded 1.1-r2 while the bundled file is 1.1-r1.
        self.assertNotIn("uugamebooster 1.1-r2", self.body)
        self.assertIn("$UU_PACKAGE_NAME", self.body)
        self.assertIn('UU_PACKAGE_NAME="$(basename "$UU_PACKAGE" .apk)"', self.workflow)

    def test_package_versions_come_from_the_manifest(self):
        self.assertIn("manifest_for()", self.body)
        for package in ("luci-app-bandix-plus", "luci-app-partexp",
                        "luci-app-statistics"):
            with self.subTest(package=package):
                self.assertIn("$(manifest_for %s)" % package, self.body)

    def test_manifest_is_available_in_the_notes_step(self):
        # manifest_for would silently resolve to nothing without this.
        self.assertIn("mapfile -t manifests", self.body)

    def test_mihomo_defaults_to_latest_and_reports_resolved_version(self):
        self.assertIn('default: "latest"', self.workflow)
        self.assertIn("GH_TOKEN: ${{ github.token }}", self.workflow)
        self.assertIn('Authorization: Bearer ${GH_TOKEN}', self.workflow)
        self.assertIn('echo "MIHOMO_RESOLVED_VERSION=${VERSION}" >> "$GITHUB_ENV"', self.workflow)
        self.assertNotIn("${{ inputs.mihomo_version }}", self.body)
        self.assertIn("MIHOMO_RESOLVED_VERSION", self.body)


if __name__ == "__main__":
    unittest.main()
