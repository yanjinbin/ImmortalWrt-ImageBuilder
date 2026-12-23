import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github/workflows/build-rockchip-25.12.x.yml"
BUILD_SCRIPT = ROOT / "rockchip/build25.sh"


class R5CServicesIntegrationTest(unittest.TestCase):
    """Verify R5C firmware integration for probe, flclash, rtp2httpd, nikki, tailscale, sqm, and neko-master."""

    def setUp(self):
        self.workflow = WORKFLOW.read_text(encoding="utf-8")
        self.build = BUILD_SCRIPT.read_text(encoding="utf-8")

    def test_probe_defaults_hide_bar_enabled(self):
        src = (ROOT / "files/etc/uci-defaults/98-probe.sh").read_text(encoding="utf-8")
        self.assertIn("uci set probe.global.hide_bar='1'", src)

    def test_flclash_version_and_defaults(self):
        self.assertIn("THEME_FLCLASH_VERSION: v0.5.3", self.workflow)
        script = ROOT / "files/etc/uci-defaults/98-flclash.sh"
        self.assertTrue(os.access(script, os.X_OK))
        src = script.read_text(encoding="utf-8")
        for fragment in (
            "uci set flclash.global.default_home='flclash'",
            "uci set flclash.global.preset='overview'",
            "uci set flclash.global.poll_interval='1'",
            "uci set flclash.global.show_services='1'",
            "health throughput topology ports_services clients",
        ):
            self.assertIn(fragment, src)

    def test_rtp2httpd_packages_and_m3u_baked(self):
        self.assertIn("RTP2HTTPD_VERSION: v3.17.2", self.workflow)
        self.assertIn("rtp2httpd-3.17.2-r1_aarch64_generic.apk", self.workflow)
        self.assertIn("luci-app-rtp2httpd-3.17.2-r1.apk", self.workflow)
        self.assertIn("luci-i18n-rtp2httpd-zh-cn-3.17.2.apk", self.workflow)
        self.assertIn("grep -q '^rtp2httpd - 3\\.17\\.2-r1$'", self.workflow)
        self.assertIn("grep -q '^luci-app-rtp2httpd - 99\\.3\\.17\\.2-r1$'", self.workflow)
        self.assertIn('PACKAGES="$PACKAGES rtp2httpd luci-app-rtp2httpd luci-i18n-rtp2httpd-zh-cn"', self.build)
        self.assertIn("shell/repin-apk-version.py", self.build)

        m3u = ROOT / "files/etc/rtp2httpd/combined.m3u"
        self.assertTrue(m3u.is_file())
        lines = m3u.read_text(encoding="utf-8").splitlines()
        self.assertGreaterEqual(len(lines), 40)
        self.assertTrue(any("#EXTINF" in line for line in lines))

    def test_tailscale_packages_and_defaults(self):
        self.assertIn(
            'PACKAGES="$PACKAGES tailscale luci-app-tailscale-community luci-i18n-tailscale-community-zh-cn"',
            self.build,
        )
        self.assertIn("grep -q '^tailscale - '", self.workflow)
        self.assertIn("grep -q '^luci-app-tailscale-community - '", self.workflow)
        script = ROOT / "files/etc/uci-defaults/98-tailscale.sh"
        self.assertTrue(os.access(script, os.X_OK))
        src = script.read_text(encoding="utf-8")
        self.assertIn("fw_mode='nftables'", src)
        self.assertIn("/etc/init.d/tailscale enable", src)

    def test_nikki_hagezi_assets_and_build_hook(self):
        mixin = ROOT / "files/etc/nikki/mixin.yaml"
        updater = ROOT / "files/etc/nikki/scripts/update-hagezi-mrs.sh"
        builder = ROOT / "shell/nikki-hagezi.sh"
        self.assertTrue(mixin.is_file())
        self.assertTrue(os.access(updater, os.X_OK))
        self.assertTrue(os.access(builder, os.X_OK))
        mixin_text = mixin.read_text(encoding="utf-8")
        self.assertIn("hagezi-pro-mini.mrs", mixin_text)
        self.assertNotIn("hagezi-tif-mini", mixin_text)
        self.assertNotIn("hagezi-tif-mini", updater.read_text(encoding="utf-8"))
        self.assertNotIn("hagezi-tif-mini", builder.read_text(encoding="utf-8"))
        self.assertIn("shell/nikki-hagezi.sh", self.workflow)
        self.assertIn("files/etc/nikki/run/ruleset/hagezi-pro-mini.mrs", self.workflow)
        self.assertNotIn("hagezi-tif-mini", self.workflow)

    def test_docker_and_neko_master_files(self):
        self.assertIn("include_docker:", self.workflow)
        self.assertIn("default: 'yes'", self.workflow)
        self.assertIn("dockerd docker docker-compose luci-app-dockerman luci-i18n-dockerman-zh-cn", self.build)

        compose = ROOT / "files/etc/neko-master/docker-compose.yml"
        init_script = ROOT / "files/etc/init.d/neko-master"
        bootstrap = ROOT / "files/usr/libexec/neko-master-bootstrap.sh"
        defaults = ROOT / "files/etc/uci-defaults/98-docker-neko.sh"
        self.assertTrue(compose.is_file())
        for path in (init_script, bootstrap, defaults):
            self.assertTrue(os.access(path, os.X_OK), f"{path} must be executable")
        compose_text = compose.read_text(encoding="utf-8")
        self.assertIn("foru17/neko-master:latest", compose_text)
        self.assertIn("network_mode: host", compose_text)
        self.assertIn("WEB_PORT=3000", compose_text)


class SqmBehaviourTest(unittest.TestCase):
    """Run 99-sqm.sh and 99-qdisc against stubbed uci/init/tc commands."""

    def run_sqm(self, dl_mbps, ul_mbps, wan_proto="pppoe", wan_dev="eth1"):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cfg_dir = root / "etc/config"
            init_dir = root / "etc/init.d"
            cfg_dir.mkdir(parents=True)
            init_dir.mkdir(parents=True)

            (cfg_dir / "sqm-settings").write_text(
                f"sqm_download_mbps={dl_mbps}\nsqm_upload_mbps={ul_mbps}\n",
                encoding="utf-8",
            )
            init_log = root / "init.log"
            sqm_init = init_dir / "sqm"
            sqm_init.write_text(f'#!/bin/sh\necho "sqm $*" >> "{init_log}"\n', encoding="utf-8")
            sqm_init.chmod(0o755)

            uci_log = root / "uci.log"
            fake_uci = root / "uci"
            fake_uci.write_text(
                "#!/bin/sh\n"
                '[ "$1" = "-q" ] && shift\n'
                'case "$1" in\n'
                '  get)\n'
                '    case "$2" in\n'
                f'      network.wan.proto) echo "{wan_proto}" ;;\n'
                f'      network.wan.device) echo "{wan_dev}" ;;\n'
                '      *) exit 1 ;;\n'
                '    esac ;;\n'
                f'  *) echo "$*" >> "{uci_log}" ;;\n'
                'esac\n',
                encoding="utf-8",
            )
            fake_uci.chmod(0o755)

            src = (ROOT / "files/etc/uci-defaults/99-sqm.sh").read_text(encoding="utf-8")
            src = (
                src.replace("/etc/config/uci-defaults-log.txt", str(root / "log.txt"))
                .replace("/etc/config/sqm-settings", "__SQM_SETTINGS__")
                .replace("/etc/config/sqm", str(cfg_dir / "sqm"))
                .replace("__SQM_SETTINGS__", str(cfg_dir / "sqm-settings"))
                .replace("/etc/init.d/sqm", str(sqm_init))
            )
            runner = root / "run.sh"
            runner.write_text(src, encoding="utf-8")
            env = {**os.environ, "PATH": f"{root}:{os.environ['PATH']}"}
            subprocess.run(["sh", str(runner)], env=env, check=True)
            return (
                uci_log.read_text(encoding="utf-8").splitlines() if uci_log.exists() else [],
                init_log.read_text(encoding="utf-8").splitlines() if init_log.exists() else [],
            )

    def test_pppoe_bandwidth_scales_to_90_percent_with_pppoe_overhead(self):
        uci_lines, init_lines = self.run_sqm(500, 60, wan_proto="pppoe")
        for expected in (
            "set sqm.eth1.enabled=1",
            "set sqm.eth1.interface=pppoe-wan",
            "set sqm.eth1.download=450000",
            "set sqm.eth1.upload=54000",
            "set sqm.eth1.qdisc=cake",
            "set sqm.eth1.script=layer_cake.qos",
            "set sqm.eth1.overhead=26",
            "set sqm.eth1.tcMTU=1534",
            "set sqm.eth1.tcMPU=64",
            "set sqm.eth1.squash_dscp=1",
            "set sqm.eth1.squash_ingress=1",
            "set sqm.eth1.iqdisc_opts=besteffort dual-dsthost nat ingress",
            "set sqm.eth1.eqdisc_opts=diffserv4 dual-srchost nat ack-filter",
            "commit sqm",
        ):
            self.assertIn(expected, uci_lines)
        self.assertIn("sqm enable", init_lines)

    def test_dhcp_wan_uses_physical_device_and_ethernet_overhead(self):
        uci_lines, init_lines = self.run_sqm(1000, 100, wan_proto="dhcp", wan_dev="eth1")
        self.assertIn("set sqm.eth1.interface=eth1", uci_lines)
        self.assertIn("set sqm.eth1.download=900000", uci_lines)
        self.assertIn("set sqm.eth1.upload=90000", uci_lines)
        self.assertIn("set sqm.eth1.overhead=18", uci_lines)
        self.assertIn("set sqm.eth1.tcMTU=1514", uci_lines)
        self.assertIn("set sqm.eth1.tcMPU=64", uci_lines)
        self.assertIn("set sqm.eth1.iqdisc_opts=besteffort dual-dsthost nat ingress", uci_lines)
        self.assertIn("sqm enable", init_lines)

    def test_zero_bandwidth_disables_sqm(self):
        uci_lines, init_lines = self.run_sqm(0, 0)
        self.assertIn("set sqm.eth1.enabled=0", uci_lines)
        self.assertIn("sqm disable", init_lines)

    def test_qdisc_hotplug_skips_when_sqm_is_enabled(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            tc_log = root / "tc.log"
            (root / "tc").write_text(f'#!/bin/sh\necho "$*" >> "{tc_log}"\n', encoding="utf-8")
            (root / "tc").chmod(0o755)
            (root / "sleep").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            (root / "sleep").chmod(0o755)
            (root / "uci").write_text(
                "#!/bin/sh\n"
                'echo "sqm.eth1.enabled=\'1\'"\n',
                encoding="utf-8",
            )
            (root / "uci").chmod(0o755)

            env = {
                **os.environ,
                "PATH": f"{root}:{os.environ['PATH']}",
                "ACTION": "ifup",
                "INTERFACE": "wan",
            }
            subprocess.run(["sh", str(ROOT / "files/etc/hotplug.d/iface/99-qdisc")], env=env, check=True)
            self.assertFalse(tc_log.exists(), "99-qdisc must not overwrite CAKE when SQM is enabled")


class Rtp2httpdAndNikkiBehaviourTest(unittest.TestCase):
    def test_rtp2httpd_follows_lan_ip_and_wan_dev(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cfg_dir = root / "etc/config"
            init_dir = root / "etc/init.d"
            m3u_dir = root / "etc/rtp2httpd"
            cfg_dir.mkdir(parents=True)
            init_dir.mkdir(parents=True)
            m3u_dir.mkdir(parents=True)
            (m3u_dir / "combined.m3u").write_text("#EXTINF:-1,CCTV1\nhttp://example.invalid/1.m3u8\n")
            init_log = root / "init.log"
            init_bin = init_dir / "rtp2httpd"
            init_bin.write_text(f'#!/bin/sh\necho "rtp2httpd $*" >> "{init_log}"\n')
            init_bin.chmod(0o755)

            uci_log = root / "uci.log"
            fake_uci = root / "uci"
            fake_uci.write_text(
                "#!/bin/sh\n"
                '[ "$1" = "-q" ] && shift\n'
                'case "$1" in\n'
                '  get)\n'
                '    case "$2" in\n'
                '      network.lan.ipaddr) echo "10.0.0.1" ;;\n'
                '      network.wan.device) echo "eth1" ;;\n'
                '      rtp2httpd.@rtp2httpd[0]) echo "rtp2httpd" ;;\n'
                '      *) exit 1 ;;\n'
                '    esac ;;\n'
                f'  *) echo "$*" >> "{uci_log}" ;;\n'
                'esac\n'
            )
            fake_uci.chmod(0o755)

            src = (ROOT / "files/etc/uci-defaults/99-rtp2httpd.sh").read_text(encoding="utf-8")
            src = (
                src.replace("/etc/config/uci-defaults-log.txt", str(root / "log.txt"))
                .replace("/etc/config/rtp2httpd", str(cfg_dir / "rtp2httpd"))
                .replace("/etc/init.d/rtp2httpd", str(init_bin))
                .replace("/etc/rtp2httpd/combined.m3u", str(m3u_dir / "combined.m3u"))
            )
            runner = root / "run.sh"
            runner.write_text(src)
            env = {**os.environ, "PATH": f"{root}:{os.environ['PATH']}"}
            subprocess.run(["sh", str(runner)], env=env, check=True)
            uci_lines = uci_log.read_text().splitlines()
            self.assertIn("add_list rtp2httpd.@rtp2httpd[0].listen=10.0.0.1:5140", uci_lines)
            self.assertIn("set rtp2httpd.@rtp2httpd[0].upstream_interface_multicast=eth1", uci_lines)
            self.assertIn("set rtp2httpd.@rtp2httpd[0].disabled=0", uci_lines)
            self.assertIn("rtp2httpd enable", init_log.read_text().splitlines())

    def test_nikki_enables_mixin_only_when_mrs_files_exist(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            init = root / "etc/init.d/nikki"
            init.parent.mkdir(parents=True)
            init.write_text("#!/bin/sh\nexit 0\n")
            init.chmod(0o755)
            cron_dir = root / "etc/crontabs"
            updater = root / "etc/nikki/scripts/update-hagezi-mrs.sh"
            updater.parent.mkdir(parents=True)
            updater.write_text("#!/bin/sh\nexit 0\n")
            updater.chmod(0o755)
            mixin = root / "etc/nikki/mixin.yaml"
            mixin.write_text("rule-providers: {}\n")
            ruleset = root / "etc/nikki/run/ruleset"
            ruleset.mkdir(parents=True)

            def run_once():
                src = (ROOT / "files/etc/uci-defaults/98-nikki.sh").read_text(encoding="utf-8")
                src = (
                    src.replace("/etc/config/uci-defaults-log.txt", str(root / "log.txt"))
                    .replace("/etc/nikki-subscription-url", str(root / "etc/nikki-subscription-url"))
                    .replace("/etc/init.d/nikki", str(init))
                    .replace("/etc/nikki/mixin.yaml", str(mixin))
                    .replace("/etc/nikki/run/ruleset", str(ruleset))
                    .replace("/etc/nikki/scripts/update-hagezi-mrs.sh", str(updater))
                    .replace("/etc/crontabs", str(cron_dir))
                )
                runner = root / "run.sh"
                runner.write_text('uci() { case "$1" in -q) return 0 ;; esac; echo "uci $*"; }\n' + src)
                return subprocess.check_output(["sh", str(runner)], text=True)

            # Without .mrs files, mixin_file_content must NOT be forced on.
            out_missing = run_once()
            self.assertNotIn("nikki.mixin.mixin_file_content=1", out_missing)

            # With hagezi-pro-mini.mrs present, mixin_file_content is enabled and cron is idempotent.
            (ruleset / "hagezi-pro-mini.mrs").write_bytes(b"MRS1")
            out_ready = run_once()
            self.assertIn("uci set nikki.mixin.mixin_file_content=1", out_ready)
            run_once()
            cron_lines = (cron_dir / "root").read_text().splitlines()
            self.assertEqual(len(cron_lines), 1)

    def test_flclash_uci_defaults_sets_menu_order_for_default_home(self):
        script = ROOT / "files/etc/uci-defaults/98-flclash.sh"
        self.assertTrue(os.access(script, os.X_OK))
        sample_menu = {
            "admin/flclash": {
                "title": "FlClash 面板",
                "order": 2,
                "action": {"type": "view", "path": "flclash/dashboard"},
                "depends": {"acl": ["luci-app-flclash"]},
            },
            "admin/system/flclash": {
                "title": "首页设置",
                "order": 35,
                "action": {"type": "view", "path": "flclash/settings"},
                "depends": {"acl": ["luci-app-flclash"]},
            },
        }
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dash = root / "www/luci-static/resources/view/flclash/dashboard.js"
            dash.parent.mkdir(parents=True)
            dash.write_text("// stub\n")
            menu_path = root / "usr/share/luci/menu.d/luci-app-flclash.json"
            menu_path.parent.mkdir(parents=True)
            menu_path.write_text(json.dumps(sample_menu, indent="\t", ensure_ascii=False) + "\n")
            cfg = root / "etc/config/flclash"
            cfg.parent.mkdir(parents=True)
            state_file = root / "home.state"
            # Simulate luci-app-flclash package shipping default_home='vantage'.
            state_file.write_text("vantage\n")
            uci_log = root / "uci.log"
            fake_uci = root / "uci"
            fake_uci.write_text(
                "#!/bin/sh\n"
                '[ "$1" = "-q" ] && shift\n'
                'case "$1" in\n'
                '  get)\n'
                '    case "$2" in\n'
                f'      flclash.global.default_home) cat "{state_file}" ;;\n'
                '      flclash.global) echo "flclash" ;;\n'
                '      flclash.global.poll_interval) echo "3" ;;\n'
                '      *) exit 1 ;;\n'
                '    esac ;;\n'
                '  set)\n'
                f'    echo "$*" >> "{uci_log}"\n'
                '    case "$2" in\n'
                f'      flclash.global.default_home=*) echo "${{2#*=}}" > "{state_file}" ;;\n'
                '    esac ;;\n'
                f'  *) echo "$*" >> "{uci_log}" ;;\n'
                'esac\n'
            )
            fake_uci.chmod(0o755)

            src = (
                script.read_text(encoding="utf-8")
                .replace("/www/luci-static/resources/view/flclash/dashboard.js", str(dash))
                .replace("/etc/config/flclash", str(cfg))
                .replace("/usr/share/luci/menu.d/luci-app-flclash.json", str(menu_path))
                .replace("/tmp/luci-indexcache*", str(root / "luci-indexcache*"))
            )
            runner = root / "run.sh"
            runner.write_text(src)
            env = {**os.environ, "PATH": f"{root}:{os.environ['PATH']}"}
            subprocess.run(["sh", str(runner)], env=env, check=True)

            uci_lines = uci_log.read_text().splitlines()
            self.assertIn("set flclash.global.default_home=flclash", uci_lines)
            self.assertIn("set flclash.global.poll_interval=1", uci_lines)
            updated = json.loads(menu_path.read_text(encoding="utf-8"))
            self.assertEqual(updated["admin/flclash"]["order"], 0)
            self.assertEqual(updated["admin/system/flclash"]["order"], 35)

    def test_sidebar_icons_patch_vantage_and_flclash_idempotently(self):
        script = ROOT / "files/etc/uci-defaults/98-luci-sidebar-icons.sh"
        self.assertTrue(os.access(script, os.X_OK), "98-luci-sidebar-icons.sh must be executable")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            res = root / "www/luci-static/resources"
            res.mkdir(parents=True)
            vantage_js = res / "menu-vantage.js"
            flclash_js = res / "menu-flclash.js"
            vantage_js.write_text(
                "const ICONS={dashboard:[['rect',{}]],generic:[['circle',{}]]};"
                "function iconFor(name){if(/overview|dashboard|home/.test(name))return'dashboard';return'generic';}\n"
            )
            flclash_js.write_text(
                "const ICONS={dashboard:[['rect',{}]],generic:[['circle',{}]]};"
                "function iconFor(name){if(/flclash|overview|dashboard|home/.test(name))return'dashboard';return'generic';}\n"
            )
            apk_db = root / "lib/apk/db/installed"
            apk_db.parent.mkdir(parents=True)
            apk_db.write_text("")

            src = (
                script.read_text(encoding="utf-8")
                .replace("/www/luci-static/resources/menu-vantage.js", str(vantage_js))
                .replace("/www/luci-static/resources/menu-flclash.js", str(flclash_js))
                .replace("/lib/apk/db/installed", str(apk_db))
            )
            runner = root / "run.sh"
            runner.write_text(src)

            subprocess.run(["sh", str(runner)], check=True)
            first_vantage = vantage_js.read_text(encoding="utf-8")
            first_flclash = flclash_js.read_text(encoding="utf-8")

            # Idempotency check on second run.
            subprocess.run(["sh", str(runner)], check=True)
            self.assertEqual(vantage_js.read_text(encoding="utf-8"), first_vantage)
            self.assertEqual(flclash_js.read_text(encoding="utf-8"), first_flclash)

            for label, content in (("vantage", first_vantage), ("flclash", first_flclash)):
                self.assertIn("flclash:[['path'", content, label)
                self.assertIn("probe:[['path'", content, label)
                node_eval = subprocess.run(
                    [
                        "node",
                        "-e",
                        content
                        + "\nconsole.log(JSON.stringify({"
                        "flclash: iconFor('flclash'),"
                        "probe: iconFor('probe'),"
                        "dashboard: iconFor('dashboard'),"
                        "hasFlclash: Array.isArray(ICONS.flclash) && ICONS.flclash.length === 3,"
                        "hasProbe: Array.isArray(ICONS.probe) && ICONS.probe.length === 2"
                        "}));",
                    ],
                    capture_output=True,
                    text=True,
                    check=True,
                )
                result = json.loads(node_eval.stdout)
                self.assertEqual(result["flclash"], "flclash", label)
                self.assertEqual(result["probe"], "probe", label)
                self.assertEqual(result["dashboard"], "dashboard", label)
                self.assertTrue(result["hasFlclash"], label)
                self.assertTrue(result["hasProbe"], label)


class RepinApkVersionTest(unittest.TestCase):
    def test_repins_apk_with_explicit_version(self):
        script = ROOT / "shell/repin-apk-version.py"
        meta = {
            "info": {
                "name": "luci-app-rtp2httpd",
                "version": "3.17.2-r1",
                "arch": "noarch",
                "depends": ["libc", "rtp2httpd"],
            },
            "scripts": {"post-install": "#!/bin/sh\nexit 0\n"},
        }
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "meta.json").write_text(json.dumps(meta))
            fake = tmp / "apk"
            fake.write_text(
                "#!/bin/sh\n"
                'cmd="$1"; shift\n'
                'case "$cmd" in\n'
                '  adbdump) cat "$FAKE_META" ;;\n'
                "  extract) echo 'extracting...' ;;\n"
                "  mkpkg)\n"
                '    out=""\n'
                '    while [ $# -gt 0 ]; do case "$1" in --output) out="$2"; shift 2;; *) shift;; esac; done\n'
                '    echo pkg > "$out" ;;\n'
                "esac\n"
            )
            fake.chmod(0o755)
            (tmp / "src.apk").write_bytes(b"x")
            env = {**os.environ, "FAKE_META": str(tmp / "meta.json")}
            result = subprocess.run(
                ["python3", str(script), str(fake), str(tmp / "src.apk"), "99.3.17.2-r1", str(tmp / "out")],
                check=True,
                capture_output=True,
                text=True,
                env=env,
            )
            produced = Path(result.stdout.strip().splitlines()[-1])
            self.assertEqual(produced.name, "luci-app-rtp2httpd-99.3.17.2-r1.apk")
            self.assertTrue(produced.is_file())


class R5CNetTuneBehaviourTest(unittest.TestCase):
    """Verify r5c-net-tune works without coreutils nproc and balances IRQ/RPS/XPS."""

    def test_init_script_uses_proc_cpuinfo_and_procd_triggers(self):
        script = ROOT / "files/etc/init.d/r5c-net-tune"
        self.assertTrue(os.access(script, os.X_OK))
        src = script.read_text(encoding="utf-8")
        code_lines = [line for line in src.splitlines() if not line.lstrip().startswith("#")]
        self.assertNotIn("nproc", "\n".join(code_lines), "BusyBox OpenWrt has no nproc; use /proc/cpuinfo")
        self.assertIn("USE_PROCD=1", src)
        self.assertIn('procd_add_raw_trigger "interface.*"', src)

    def test_apply_tune_writes_irq_rps_and_xps(self):
        src = (ROOT / "files/etc/init.d/r5c-net-tune").read_text(encoding="utf-8")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proc = root / "proc"
            proc.mkdir()
            (proc / "cpuinfo").write_text(
                "\n".join(f"processor\t: {i}" for i in range(4)) + "\n",
                encoding="utf-8",
            )
            irq_map = {
                "108": "eth0-0",
                "109": "eth0-1",
                "124": "eth0-16",
                "126": "eth0-18",
                "140": "eth1-0",
                "141": "eth1-1",
                "156": "eth1-16",
                "158": "eth1-18",
            }
            (proc / "interrupts").write_text(
                "\n".join(f" {irq}: 0 0 0 0 ITS-PCI-MSIX 0 Edge {name}" for irq, name in irq_map.items()) + "\n",
                encoding="utf-8",
            )
            for irq in irq_map:
                d = proc / "irq" / irq
                d.mkdir(parents=True)
                (d / "smp_affinity").write_text("f\n", encoding="utf-8")

            sys_net = root / "sys/class/net"
            for dev in ("eth0", "eth1"):
                for q in ("rx-0", "rx-1"):
                    qd = sys_net / dev / "queues" / q
                    qd.mkdir(parents=True)
                    (qd / "rps_cpus").write_text("0\n", encoding="utf-8")
                    (qd / "rps_flow_cnt").write_text("0\n", encoding="utf-8")
                for q in ("tx-0", "tx-1"):
                    qd = sys_net / dev / "queues" / q
                    qd.mkdir(parents=True)
                    (qd / "xps_cpus").write_text("0\n", encoding="utf-8")

            patched = (
                src.replace("#!/bin/sh /etc/rc.common", "#!/bin/sh")
                .replace("/proc/cpuinfo", str(proc / "cpuinfo"))
                .replace("/proc/interrupts", str(proc / "interrupts"))
                .replace("/proc/irq/", str(proc / "irq") + "/")
                .replace("/sys/class/net/", str(sys_net) + "/")
            )
            runner = root / "run.sh"
            runner.write_text(patched + "\nstart_service\n", encoding="utf-8")
            subprocess.run(["sh", str(runner)], check=True)

            expected_irq = {
                "140": "2",
                "141": "4",
                "156": "4",
                "158": "1",
                "108": "8",
                "109": "1",
                "124": "8",
                "126": "2",
            }
            for irq, mask in expected_irq.items():
                self.assertEqual((proc / "irq" / irq / "smp_affinity").read_text().strip(), mask)
            for dev in ("eth0", "eth1"):
                for q in ("rx-0", "rx-1"):
                    self.assertEqual((sys_net / dev / "queues" / q / "rps_cpus").read_text().strip(), "f")
                    self.assertEqual((sys_net / dev / "queues" / q / "rps_flow_cnt").read_text().strip(), "16384")
                self.assertEqual((sys_net / dev / "queues" / "tx-0" / "xps_cpus").read_text().strip(), "3")
                self.assertEqual((sys_net / dev / "queues" / "tx-1" / "xps_cpus").read_text().strip(), "c")

    def test_uci_defaults_agree_on_packet_steering_2_and_16384_flows(self):
        r5c_defaults = (ROOT / "files/etc/uci-defaults/97-r5c-net-tune.sh").read_text(encoding="utf-8")
        sysctl_defaults = (ROOT / "files/etc/uci-defaults/97-sysctl-network.sh").read_text(encoding="utf-8")
        for text in (r5c_defaults, sysctl_defaults):
            self.assertIn("uci set network.globals.packet_steering='2'", text)
            self.assertIn("uci set network.globals.steering_flows='16384'", text)


class DockerNekoDefaultsTest(unittest.TestCase):
    """Verify 98-docker-neko.sh avoids nested overlayfs (/opt/docker) when /overlay is mounted."""

    def run_docker_defaults(self, mounts_content, current_root=""):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "etc/config").mkdir(parents=True)
            (root / "etc/init.d").mkdir(parents=True)
            for svc in ("dockerd", "neko-master"):
                p = root / "etc/init.d" / svc
                p.write_text("#!/bin/sh\nexit 0\n")
                p.chmod(0o755)
            mounts = root / "mounts"
            mounts.write_text(mounts_content, encoding="utf-8")
            (root / "dockerd").write_text("#!/bin/sh\nexit 0\n")
            (root / "dockerd").chmod(0o755)
            uci_log = root / "uci.log"
            fake_uci = root / "uci"
            fake_uci.write_text(
                "#!/bin/sh\n"
                '[ "$1" = "-q" ] && shift\n'
                'case "$1" in\n'
                '  get)\n'
                '    case "$2" in\n'
                f'      dockerd.globals.data_root) printf "%s" "{current_root}" ;;\n'
                '      dockerd.globals) echo "globals" ;;\n'
                '      *) exit 1 ;;\n'
                '    esac ;;\n'
                f'  *) echo "$*" >> "{uci_log}" ;;\n'
                'esac\n'
            )
            fake_uci.chmod(0o755)
            src = (
                (ROOT / "files/etc/uci-defaults/98-docker-neko.sh")
                .read_text(encoding="utf-8")
                .replace("/etc/config/uci-defaults-log.txt", str(root / "log.txt"))
                .replace("/etc/config/dockerd", str(root / "etc/config/dockerd"))
                .replace("/etc/init.d/dockerd", str(root / "etc/init.d/dockerd"))
                .replace("/etc/init.d/neko-master", str(root / "etc/init.d/neko-master"))
                .replace("/proc/mounts", str(mounts))
            )
            runner = root / "run.sh"
            runner.write_text(src)
            env = {**os.environ, "PATH": f"{root}:{os.environ['PATH']}"}
            subprocess.run(["sh", str(runner)], env=env, check=True)
            return uci_log.read_text(encoding="utf-8").splitlines()

    def test_prefers_overlay_backing_fs_over_opt_docker(self):
        uci_lines = self.run_docker_defaults(
            "/dev/loop0 /overlay f2fs rw,relatime 0 0\n"
            "overlayfs:/overlay / overlay rw,lowerdir=/,upperdir=/overlay/upper 0 0\n",
            current_root="/opt/docker/",
        )
        self.assertIn("set dockerd.globals.data_root=/overlay/docker/", uci_lines)

    def test_prefers_mmcblk1p3_when_mounted(self):
        uci_lines = self.run_docker_defaults(
            "/dev/loop0 /overlay f2fs rw,relatime 0 0\n"
            "/dev/mmcblk1p3 /mnt/mmcblk1p3 ext4 rw,relatime 0 0\n",
            current_root="/opt/docker/",
        )
        self.assertIn("set dockerd.globals.data_root=/mnt/mmcblk1p3/docker/", uci_lines)


if __name__ == "__main__":
    unittest.main()
