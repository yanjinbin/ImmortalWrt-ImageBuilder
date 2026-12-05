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
        for variable in ("UNIWRT_VERSION", "FOOTSTRAP_VERSION",
                         "NIKKI_VERSION", "THEME_AERIS_VERSION",
                         "THEME_VANTAGE_VERSION", "THEME_7DOLLAR_VERSION"):
            with self.subTest(variable=variable):
                self.assertNotIn("${{ env.%s }}" % variable, self.body)

    def test_notes_print_the_resolved_tags(self):
        self.assertIn("$UNIWRT_TAG", self.body)
        self.assertIn("$FOOTSTRAP_TAG", self.body)
        self.assertIn("$NIKKI_TAG", self.body)
        # Tags are captured from the downloaded release, not from the inputs.
        self.assertIn("UNIWRT_TAG=\"$(cat /tmp/uniwrt.pkg.tag", self.workflow)
        self.assertIn("FOOTSTRAP_TAG=\"$(cat /tmp/footstrap.pkg.tag", self.workflow)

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


if __name__ == "__main__":
    unittest.main()
