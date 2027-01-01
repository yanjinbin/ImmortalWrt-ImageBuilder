#!/bin/sh
# Replace LuCI's fork-heavy getCPUUsage (top -n1 | awk) and getCPUInfo (/sbin/cpuinfo)
# RPC handlers with pure ucode /proc/stat + sysfs reads inside rpcd.
# Eliminates observer-effect CPU spikes on the LuCI Status page.
# Idempotent and safe across luci-base upgrades.

set -eu

TARGET="${LUCI_RPC_FILE:-/usr/share/rpcd/ucode/luci}"
RPCD_INIT="${RPCD_INIT:-/etc/init.d/rpcd}"

[ -f "$TARGET" ] || exit 0

patch_info=0
patch_usage=0
grep -q "popen('/sbin/cpuinfo')" "$TARGET" && patch_info=1
grep -q "popen('top -n1" "$TARGET" && patch_usage=1

[ "$patch_info" -eq 0 ] && [ "$patch_usage" -eq 0 ] && exit 0

need_helpers=1
grep -q 'function read_cpu_stat()' "$TARGET" && need_helpers=0

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/luci-cpu-patch.XXXXXX")"
trap 'rm -rf "$WORKDIR"' EXIT INT TERM

cat <<'EOF' > "$WORKDIR/helpers.uc"
let cpu_stat_prev = null;
let cpu_usage_cached = null;
let cpu_static_info = null;

function read_cpu_stat() {
	const raw = readfile('/proc/stat');
	if (!raw)
		return null;

	const first = split(raw, '\n')[0] || '';
	const m = match(trim(first), /^cpu\s+(.+)$/);
	if (!m)
		return null;

	const parts = split(m[1], /\s+/);
	let total = 0;
	for (let i = 0; i < length(parts); i++)
		total += int(parts[i]);

	const idle = int(parts[3]) + int(parts[4] || 0);
	const c = clock(true);
	return { total, idle, ts: c[0] * 1000 + int(c[1] / 1000000) };
}

function get_cpu_static_info() {
	if (cpu_static_info)
		return cpu_static_info;

	const raw = readfile('/proc/cpuinfo') || '';
	let arch = '?';
	let cores = 0;
	let fallback_mhz = '';
	for (let line in split(raw, '\n')) {
		if (arch == '?') {
			const m = match(line, /^model name\s*:\s*(.+)$/);
			if (m)
				arch = trim(m[1]);
		}
		if (!length(fallback_mhz)) {
			const fm = match(line, /^cpu MHz\s*:\s*([0-9.]+)/);
			if (fm)
				fallback_mhz = sprintf('%.0fMHz', +fm[1]);
		}
		if (match(line, /^processor\s*:/))
			cores++;
	}

	cpu_static_info = { arch, cores, fallback_mhz };
	return cpu_static_info;
}

EOF

cat <<'EOF' > "$WORKDIR/getCPUInfo.uc"
	getCPUInfo: {
		call: function() {
			const info = get_cpu_static_info();
			const freqs = [];
			for (let p in glob('/sys/devices/system/cpu/cpufreq/policy*/cpuinfo_cur_freq') || []) {
				const v = trim(readfile(p) || '');
				if (length(v))
					push(freqs, sprintf('%.0fMHz', int(v) / 1000.0));
			}
			const freq = length(freqs) ? join(' ', freqs) : info.fallback_mhz;
			const t = trim(readfile('/sys/class/thermal/thermal_zone0/temp') || '');
			const temp = length(t) ? sprintf('%.1f°C', int(t) / 1000.0) : '';
			const extra = join(', ', filter([freq, temp], (x) => length(x) > 0));
			const cpuinfo = extra ? sprintf('%s x %d (%s)', info.arch, info.cores, extra) : sprintf('%s x %d', info.arch, info.cores);
			return { cpuinfo };
		}
	},
EOF

cat <<'EOF' > "$WORKDIR/getCPUUsage.uc"
	getCPUUsage: {
		call: function() {
			let cur = read_cpu_stat();
			if (!cur)
				return { cpuusage: '?' };

			if (!cpu_stat_prev) {
				const prev = cur;
				sleep(250);
				cur = read_cpu_stat();
				if (!cur)
					return { cpuusage: '?' };
				const dt = cur.total - prev.total;
				const di = cur.idle - prev.idle;
				const pct = dt > 0 ? ((dt - di) * 100.0 / dt) : 0.0;
				cpu_stat_prev = cur;
				cpu_usage_cached = sprintf('%.1f%%', pct < 0 ? 0.0 : (pct > 100 ? 100.0 : pct));
				return { cpuusage: cpu_usage_cached };
			}

			if (cpu_usage_cached && (cur.ts - cpu_stat_prev.ts) < 1000)
				return { cpuusage: cpu_usage_cached };

			const dt = cur.total - cpu_stat_prev.total;
			const di = cur.idle - cpu_stat_prev.idle;
			if (dt > 0) {
				const pct = (dt - di) * 100.0 / dt;
				cpu_usage_cached = sprintf('%.1f%%', pct < 0 ? 0.0 : (pct > 100 ? 100.0 : pct));
				cpu_stat_prev = cur;
			}

			return { cpuusage: cpu_usage_cached || '0.0%' };
		}
	},
EOF

OUT="$WORKDIR/luci.patched"

awk \
	-v need_helpers="$need_helpers" \
	-v patch_info="$patch_info" \
	-v patch_usage="$patch_usage" \
	-v helpers_file="$WORKDIR/helpers.uc" \
	-v info_file="$WORKDIR/getCPUInfo.uc" \
	-v usage_file="$WORKDIR/getCPUUsage.uc" '
function emit_file(path,    line) {
	while ((getline line < path) > 0)
		print line
	close(path)
}
function brace_delta(s,    n, i, ch, d) {
	d = 0
	n = length(s)
	for (i = 1; i <= n; i++) {
		ch = substr(s, i, 1)
		if (ch == "{") d++
		else if (ch == "}") d--
	}
	return d
}
BEGIN {
	in_skip = 0
	depth = 0
	inserted_helpers = 0
	replaced_info = 0
	replaced_usage = 0
}
{
	if (in_skip) {
		depth += brace_delta($0)
		if (depth <= 0) {
			in_skip = 0
		}
		next
	}

	if (need_helpers == 1 && inserted_helpers == 0 && $0 ~ /^function shellquote\(s\) \{/) {
		emit_file(helpers_file)
		inserted_helpers = 1
	}

	if (patch_info == 1 && replaced_info == 0 && $0 ~ /^[[:space:]]*getCPUInfo:[[:space:]]*\{/) {
		emit_file(info_file)
		replaced_info = 1
		depth = brace_delta($0)
		if (depth > 0) in_skip = 1
		next
	}

	if (patch_usage == 1 && replaced_usage == 0 && $0 ~ /^[[:space:]]*getCPUUsage:[[:space:]]*\{/) {
		emit_file(usage_file)
		replaced_usage = 1
		depth = brace_delta($0)
		if (depth > 0) in_skip = 1
		next
	}

	print $0
}
END {
	if (need_helpers == 1 && inserted_helpers == 0) exit 2
	if (patch_info == 1 && replaced_info == 0) exit 3
	if (patch_usage == 1 && replaced_usage == 0) exit 4
}
' "$TARGET" > "$OUT"

if command -v ucode >/dev/null 2>&1; then
	ucode -c -o /dev/null "$OUT"
fi

chmod 644 "$OUT"
mv -f "$OUT" "$TARGET"

if [ -x "$RPCD_INIT" ] && "$RPCD_INIT" running >/dev/null 2>&1; then
	"$RPCD_INIT" restart >/dev/null 2>&1 || true
fi

exit 0
