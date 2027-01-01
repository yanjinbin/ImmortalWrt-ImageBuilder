import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "files/etc/uci-defaults/98-luci-cpu-usage.sh"

SAMPLE_LUCI_RPC = """// Copyright 2022 Jo-Philipp Wich <jo@mein.io>
'use strict';

import { access, popen, glob, readfile, error } from 'fs';

function shellquote(s) {
	return `'${replace(s, "'", "'\\\\''")}'`;
}

const methods = {
	getCPUBench: {
		call: function() {
			return { cpubench: readfile('/etc/bench.log') || '' };
		}
	},

	getCPUInfo: {
		call: function() {
			if (!access('/sbin/cpuinfo'))
				return {};

			const fd = popen('/sbin/cpuinfo');
			if (fd) {
				let cpuinfo = fd.read('all');
				if (!cpuinfo)
					cpuinfo = '?';
				fd.close();

				return { cpuinfo: cpuinfo };
			} else {
				return { cpuinfo: error() };
			}
		}
	},

	getCPUUsage: {
		call: function() {
			const fd = popen('top -n1 | awk \\'/^CPU/ {printf("%d%", 100 - $8)}\\'');
			if (fd) {
				let cpuusage = fd.read('all');
				if (!cpuusage)
					cpuusage = '?';
				fd.close();

				return { cpuusage: cpuusage };
			} else {
				return { cpuusage: error() };
			}
		}
	},

	getTempInfo: {
		call: function() {
			return {};
		}
	},
};
"""


class LuCiCpuUsageDefaultsTest(unittest.TestCase):
    """Verify 98-luci-cpu-usage.sh patches LuCI's fork-heavy CPU RPC handlers safely and idempotently."""

    def run_script(self, target_content, ucode_rc=0, rpcd_running=False):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / "luci"
            if target_content is not None:
                target.write_text(target_content, encoding="utf-8")

            bin_dir = root / "bin"
            bin_dir.mkdir()
            ucode_log = root / "ucode.log"
            fake_ucode = bin_dir / "ucode"
            fake_ucode.write_text(
                "#!/bin/sh\n"
                f'echo "$*" >> "{ucode_log}"\n'
                f"exit {ucode_rc}\n",
                encoding="utf-8",
            )
            fake_ucode.chmod(0o755)

            rpcd_log = root / "rpcd.log"
            fake_rpcd = root / "rpcd"
            fake_rpcd.write_text(
                "#!/bin/sh\n"
                f'echo "$*" >> "{rpcd_log}"\n'
                f'if [ "$1" = "running" ]; then exit {0 if rpcd_running else 1}; fi\n'
                "exit 0\n",
                encoding="utf-8",
            )
            fake_rpcd.chmod(0o755)

            env = {
                **os.environ,
                "PATH": f"{bin_dir}:{os.environ['PATH']}",
                "LUCI_RPC_FILE": str(target),
                "RPCD_INIT": str(fake_rpcd),
            }
            proc = subprocess.run(
                ["sh", str(SCRIPT)],
                env=env,
                capture_output=True,
                text=True,
            )
            return (
                proc,
                target.read_text(encoding="utf-8") if target.exists() else None,
                ucode_log.read_text(encoding="utf-8").splitlines() if ucode_log.exists() else [],
                rpcd_log.read_text(encoding="utf-8").splitlines() if rpcd_log.exists() else [],
            )

    def test_script_is_executable(self):
        self.assertTrue(SCRIPT.is_file())
        self.assertTrue(os.access(SCRIPT, os.X_OK), "98-luci-cpu-usage.sh must be executable")

    def test_patches_both_handlers_and_is_idempotent(self):
        proc, patched, ucode_calls, rpcd_calls = self.run_script(SAMPLE_LUCI_RPC, rpcd_running=True)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNotIn("popen('top -n1", patched)
        self.assertNotIn("popen('/sbin/cpuinfo')", patched)
        self.assertIn("function read_cpu_stat()", patched)
        self.assertIn("function get_cpu_static_info()", patched)
        self.assertIn("readfile('/proc/stat')", patched)
        self.assertIn("getCPUBench:", patched)
        self.assertIn("getTempInfo:", patched)
        self.assertEqual(len(ucode_calls), 1)
        self.assertIn("-c -o /dev/null", ucode_calls[0])
        self.assertEqual(rpcd_calls, ["running", "restart"])

        # Second run must be a no-op with identical file contents.
        proc2, patched2, ucode_calls2, rpcd_calls2 = self.run_script(patched, rpcd_running=True)
        self.assertEqual(proc2.returncode, 0, proc2.stderr)
        self.assertEqual(patched2, patched)
        self.assertEqual(ucode_calls2, [])
        self.assertEqual(rpcd_calls2, [])

    def test_skips_rpcd_restart_when_not_running(self):
        proc, _, _, rpcd_calls = self.run_script(SAMPLE_LUCI_RPC, rpcd_running=False)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(rpcd_calls, ["running"])

    def test_keeps_original_file_if_ucode_syntax_check_fails(self):
        proc, after, _, rpcd_calls = self.run_script(SAMPLE_LUCI_RPC, ucode_rc=1, rpcd_running=True)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(after, SAMPLE_LUCI_RPC)
        self.assertEqual(rpcd_calls, [])

    def test_noop_when_target_missing_or_already_native(self):
        proc_missing, content_missing, _, _ = self.run_script(None)
        self.assertEqual(proc_missing.returncode, 0, proc_missing.stderr)
        self.assertIsNone(content_missing)

        native = "// already native\nconst methods = { getCPUUsage: { call: () => ({ cpuusage: '1%' }) } };\n"
        proc_native, after_native, ucode_calls, _ = self.run_script(native)
        self.assertEqual(proc_native.returncode, 0, proc_native.stderr)
        self.assertEqual(after_native, native)
        self.assertEqual(ucode_calls, [])


if __name__ == "__main__":
    unittest.main()
