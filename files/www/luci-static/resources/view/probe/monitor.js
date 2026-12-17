'use strict';
'require view';
'require uci';
'require rpc';
'require ui';

var DEFAULT_URL = 'https://cf-server-monitor.yanjinbin.workers.dev/';
var ALLOWED_HEIGHTS = [
	{ value: 'calc(100vh - 150px)', label: '自适应铺满视口（推荐）' },
	{ value: '700px', label: '固定 700px' },
	{ value: '850px', label: '固定 850px' },
	{ value: '1000px', label: '固定 1000px' }
];

var callCheck = rpc.declare({
	object: 'luci.probe',
	method: 'check',
	params: [ 'url' ],
	expect: {}
});

var callSetConfig = rpc.declare({
	object: 'luci.probe',
	method: 'set_config',
	params: [ 'url', 'open_mode', 'strict_sandbox', 'height', 'hide_bar' ],
	expect: {}
});

function parseSafeUrl(raw) {
	var text = String(raw || '').trim();
	if (!text) return null;
	try {
		var u = new URL(text);
		if (u.protocol !== 'http:' && u.protocol !== 'https:')
			return null;
		return u;
	} catch (e) {
		return null;
	}
}

function matchFrameAncestorToken(token, pageOrigin, targetOrigin) {
	var t = String(token || '').trim().toLowerCase();
	if (!t) return false;
	if (t === '*') return true;
	if (t === "'none'") return false;
	if (t === "'self'") return pageOrigin === targetOrigin;

	var pageUrl;
	try {
		pageUrl = new URL(pageOrigin);
	} catch (e) {
		return false;
	}

	if (/^[a-z][a-z0-9+.-]*:$/.test(t))
		return pageUrl.protocol === t;

	t = t.replace(/^'+|'+$/g, '');
	var m = t.match(/^(?:(https?):\/\/)?(\*\.)?([^/:]+)(?::(\d+|\*))?$/);
	if (!m) return false;

	var scheme = m[1];
	var wildcardSub = !!m[2];
	var host = m[3];
	var port = m[4];

	if (scheme && pageUrl.protocol !== (scheme + ':'))
		return false;

	var pHost = pageUrl.hostname.toLowerCase();
	if (wildcardSub) {
		if (!(pHost === host || pHost.endsWith('.' + host)))
			return false;
	} else if (pHost !== host) {
		return false;
	}

	if (port && port !== '*') {
		var pPort = pageUrl.port || (pageUrl.protocol === 'https:' ? '443' : '80');
		if (pPort !== port) return false;
	}
	return true;
}

function evaluateSecurity(targetUrl, checkRes) {
	var parsed = parseSafeUrl(targetUrl);
	if (!parsed) {
		return {
			level: 'error',
			canEmbed: false,
			badge: '地址无效',
			title: '目标地址格式无效或不安全',
			detail: '仅允许 http:// 或 https:// 协议，已拒绝潜在不安全协议（如 javascript:/data:）。'
		};
	}

	var pageOrigin = window.location.origin;
	var targetOrigin = parsed.origin;

	if (window.location.protocol === 'https:' && parsed.protocol === 'http:') {
		return {
			level: 'error',
			canEmbed: false,
			reason: 'mixed_content',
			badge: 'Mixed Content 拦截',
			title: '浏览器禁止在 HTTPS 页面内嵌 HTTP 目标',
			detail: '当前通过 HTTPS 访问 LuCI，浏览器安全策略会直接拦截 http:// 内嵌框架。你可以改用 HTTP 访问 LuCI、将探针地址改为 HTTPS，或直接在新窗口打开。',
			parsed: parsed
		};
	}

	if (!checkRes || checkRes.ok === false) {
		return {
			level: 'warn',
			canEmbed: true,
			badge: '连通性检查失败',
			title: '路由器未能完成目标响应头预检',
			detail: (checkRes && checkRes.error) ? ('检测详情：' + checkRes.error) : '目标暂时不可达或响应超时，仍可尝试加载或在新窗口打开。',
			parsed: parsed
		};
	}

	var xfo = String(checkRes.x_frame_options || '').trim();
	var xfoUpper = xfo.toUpperCase();
	if (xfoUpper) {
		if (xfoUpper === 'DENY' || (xfoUpper === 'SAMEORIGIN' && pageOrigin !== targetOrigin) || xfoUpper.indexOf('ALLOW-FROM') === 0) {
			return {
				level: 'error',
				canEmbed: false,
				reason: 'xfo',
				badge: 'X-Frame-Options 禁止嵌入',
				title: '目标站点设置了 X-Frame-Options: ' + xfo,
				detail: '浏览器出于防点击劫持策略拒绝在 iframe 中渲染该页面。请在新标签页打开，或将展示模式切换为「仅新窗口打开」。',
				parsed: parsed
			};
		}
	}

	var fa = String(checkRes.frame_ancestors || '').trim();
	if (fa) {
		var tokens = fa.split(/\s+/);
		var allowed = false;
		if (tokens.indexOf("'none'") === -1) {
			for (var i = 0; i < tokens.length; i++) {
				if (matchFrameAncestorToken(tokens[i], pageOrigin, targetOrigin)) {
					allowed = true;
					break;
				}
			}
		}
		if (!allowed) {
			return {
				level: 'error',
				canEmbed: false,
				reason: 'csp',
				badge: 'CSP frame-ancestors 禁止嵌入',
				title: '目标站点 CSP 限制了允许嵌入的父页面（frame-ancestors ' + fa + '）',
				detail: '当前 LuCI 来源为 ' + pageOrigin + '，不在目标允许列表中。请在新标签页打开，或修改目标站点的 CSP frame-ancestors 策略。',
				parsed: parsed
			};
		}
	}

	if (checkRes.tls_warning) {
		return {
			level: 'warn',
			canEmbed: true,
			reason: 'tls',
			badge: 'TLS 证书未受信任',
			title: '目标 HTTPS 证书未通过系统信任链校验',
			detail: '若使用的是自签名证书，浏览器可能会拒绝在内嵌框架中加载。可先在新窗口打开并信任证书，或配置受信任证书。',
			parsed: parsed
		};
	}

	if (checkRes.http_code >= 400) {
		return {
			level: 'warn',
			canEmbed: true,
			badge: 'HTTP ' + checkRes.http_code,
			title: '目标返回状态码 HTTP ' + checkRes.http_code,
			detail: '页面仍会尝试在内嵌框架中加载，若显示异常请点击右上角「新窗口」检查。',
			parsed: parsed
		};
	}

	return {
		level: 'ok',
		canEmbed: true,
		badge: fa ? ('CSP 已放行 (' + fa + ')') : '允许嵌入',
		title: '',
		detail: '',
		parsed: parsed
	};
}

function injectStyles() {
	if (document.getElementById('probe-monitor-styles'))
		return;
	var style = document.createElement('style');
	style.id = 'probe-monitor-styles';
	style.textContent = [
		'body[data-page="admin-probe"] .vt-main { max-width: none; padding: 8px 10px; }',
		'body[data-page="admin-probe"].probe-bar-hidden .vt-main { padding: 0; }',
		'body[data-page="admin-probe"] .vt-foot { display: none; }',
		'#probe-root { display: flex; flex-direction: column; gap: 10px; position: relative; width: 100%; }',
		'#probe-root.is-bar-hidden { gap: 0; }',
		'#probe-root .probe-bar { display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: 10px; padding: 10px 14px; border-radius: var(--r-lg, 12px); background: var(--s1, rgba(255,255,255,0.04)); border: 1px solid var(--line-1, rgba(128,128,128,0.22)); }',
		'#probe-root .probe-bar[hidden] { display: none; }',
		'#probe-root .probe-title-wrap { display: flex; align-items: center; flex-wrap: wrap; gap: 10px; min-width: 0; }',
		'#probe-root .probe-title { margin: 0; font-size: 15px; font-weight: 600; display: inline-flex; align-items: center; gap: 6px; }',
		'#probe-root .probe-url-pill { max-width: 360px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-size: 12px; font-family: var(--mono, monospace); padding: 3px 9px; border-radius: 999px; background: var(--s2, rgba(128,128,128,0.12)); border: 1px solid var(--line-1, rgba(128,128,128,0.2)); color: inherit; text-decoration: none; opacity: 0.88; }',
		'#probe-root .probe-url-pill:hover { opacity: 1; text-decoration: underline; }',
		'#probe-root .probe-badge { font-size: 12px; padding: 2px 8px; border-radius: 999px; font-weight: 500; border: 1px solid transparent; }',
		'#probe-root .probe-badge.is-ok { background: rgba(16, 185, 129, 0.14); color: #10b981; border-color: rgba(16, 185, 129, 0.28); }',
		'#probe-root .probe-badge.is-warn { background: rgba(245, 158, 11, 0.15); color: #f59e0b; border-color: rgba(245, 158, 11, 0.32); }',
		'#probe-root .probe-badge.is-error { background: rgba(239, 68, 68, 0.14); color: #ef4444; border-color: rgba(239, 68, 68, 0.32); }',
		'#probe-root .probe-badge.is-pending { background: rgba(128, 128, 128, 0.14); color: inherit; opacity: 0.75; }',
		'#probe-root .probe-actions { display: flex; align-items: center; flex-wrap: wrap; gap: 8px; }',
		'#probe-root .probe-btn { display: inline-flex; align-items: center; gap: 5px; padding: 5px 11px; border-radius: 8px; font-size: 13px; font-weight: 500; cursor: pointer; border: 1px solid var(--line-1, rgba(128,128,128,0.28)); background: var(--s2, rgba(128,128,128,0.1)); color: inherit; text-decoration: none; line-height: 1.3; }',
		'#probe-root .probe-btn:hover { background: var(--s3, rgba(128,128,128,0.18)); }',
		'#probe-root .probe-btn.is-primary { background: var(--accent, #2563eb); border-color: transparent; color: #fff; }',
		'#probe-root .probe-settings { padding: 14px 16px; margin: 0; border-radius: var(--r-lg, 12px); background: var(--s1, rgba(255,255,255,0.04)); border: 1px solid var(--line-1, rgba(128,128,128,0.24)); display: flex; flex-direction: column; gap: 14px; }',
		'#probe-root.is-bar-hidden .probe-settings { margin: 8px 10px; }',
		'#probe-root .probe-settings[hidden] { display: none; }',
		'#probe-root .probe-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(240px, 1fr)); gap: 14px; }',
		'#probe-root .probe-field { display: flex; flex-direction: column; gap: 6px; }',
		'#probe-root .probe-field.is-wide { grid-column: 1 / -1; }',
		'#probe-root .probe-field label { font-size: 13px; font-weight: 500; }',
		'#probe-root .probe-field .probe-hint { font-size: 12px; opacity: 0.72; line-height: 1.45; }',
		'#probe-root .probe-input-row { display: flex; gap: 8px; flex-wrap: wrap; }',
		'#probe-root .probe-input-row input { flex: 1 1 280px; min-width: 0; }',
		'#probe-root .probe-alert { padding: 14px 16px; border-radius: var(--r-lg, 12px); border: 1px solid rgba(245, 158, 11, 0.35); background: rgba(245, 158, 11, 0.08); display: flex; flex-direction: column; gap: 8px; }',
		'#probe-root.is-bar-hidden .probe-alert { margin: 8px 10px; }',
		'#probe-root .probe-alert[hidden] { display: none; }',
		'#probe-root .probe-alert.is-error { border-color: rgba(239, 68, 68, 0.38); background: rgba(239, 68, 68, 0.08); }',
		'#probe-root .probe-alert-title { font-weight: 600; font-size: 14px; }',
		'#probe-root .probe-alert-desc { font-size: 13px; opacity: 0.88; line-height: 1.5; }',
		'#probe-root .probe-alert-actions { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 2px; }',
		'#probe-root .probe-frame-wrap { position: relative; width: 100%; border-radius: var(--r-lg, 12px); overflow: hidden; border: 1px solid var(--line-1, rgba(128,128,128,0.22)); background: var(--s1, rgba(0,0,0,0.08)); }',
		'#probe-root.is-bar-hidden .probe-frame-wrap { border-radius: 0; border: 0; }',
		'#probe-root .probe-frame-wrap.is-css-fullscreen { position: fixed; inset: 0; z-index: 2000; border-radius: 0; border: 0; height: 100vh !important; background: #0b1020; }',
		'#probe-root .probe-frame { width: 100%; height: 100%; border: 0; display: block; background: transparent; }',
		'#probe-root .probe-exit-fs { position: absolute; top: 12px; right: 12px; z-index: 10; display: none; }',
		'#probe-root .probe-frame-wrap.is-css-fullscreen .probe-exit-fs { display: inline-flex; }',
		'#probe-root .probe-float-bar { position: absolute; bottom: 14px; right: 14px; z-index: 9; display: inline-flex; align-items: center; gap: 6px; opacity: 0.35; transition: opacity .15s ease; }',
		'#probe-root .probe-float-bar:hover, #probe-root .probe-float-bar:focus-within { opacity: 1; }',
		'#probe-root .probe-float-bar[hidden] { display: none; }',
		'#probe-root .probe-float-btn { padding: 5px 10px; border-radius: 999px; font-size: 12px; font-weight: 500; cursor: pointer; border: 1px solid rgba(255,255,255,0.22); background: rgba(15, 23, 42, 0.78); color: #f8fafc; backdrop-filter: blur(8px); -webkit-backdrop-filter: blur(8px); }',
		'#probe-root .probe-empty { padding: 42px 20px; text-align: center; display: flex; flex-direction: column; align-items: center; gap: 12px; border-radius: var(--r-lg, 12px); background: var(--s1, rgba(255,255,255,0.04)); border: 1px dashed var(--line-1, rgba(128,128,128,0.3)); }',
		'.probe-topbar-pill { display: inline-flex; align-items: center; gap: 5px; height: 30px; padding: 0 10px; border-radius: 999px; font-size: 12px; font-weight: 500; cursor: pointer; border: 1px solid var(--line-1, rgba(128,128,128,0.26)); background: var(--s1, transparent); color: var(--text-2, inherit); }',
		'.probe-topbar-pill:hover { color: var(--text, inherit); background: var(--s2, rgba(128,128,128,0.12)); }',
		'.probe-topbar-pill[hidden] { display: none; }'
	].join('\n');
	document.head.appendChild(style);
}

return view.extend({
	handleSaveApply: null,
	handleSave: null,
	handleReset: null,

	load: function() {
		return uci.load('probe');
	},

	getConfig: function() {
		return {
			url: uci.get('probe', 'global', 'url') || DEFAULT_URL,
			open_mode: uci.get('probe', 'global', 'open_mode') || 'embed',
			strict_sandbox: uci.get('probe', 'global', 'strict_sandbox') || '0',
			height: uci.get('probe', 'global', 'height') || 'calc(100vh - 150px)',
			hide_bar: uci.get('probe', 'global', 'hide_bar') || '0'
		};
	},

	render: function() {
		injectStyles();
		var cfg = this.getConfig();
		var barTemporarilyShown = false;
		var rootEl = null;
		var topBar = null;
		var floatBar = null;
		var topbarToggleBtn = null;
		var settingsPanel = null;

		var urlPill = E('a', {
			'class': 'probe-url-pill',
			'href': parseSafeUrl(cfg.url) ? cfg.url : '#',
			'target': '_blank',
			'rel': 'noopener noreferrer',
			'referrerpolicy': 'no-referrer',
			'title': cfg.url
		}, [ cfg.url ]);

		var badgeEl = E('span', { 'class': 'probe-badge is-pending' }, [ '安全策略检测中…' ]);
		var alertBox = E('div', { 'hidden': 'hidden' });
		var stageEl = E('div', {});

		var urlInput = E('input', {
			'type': 'url',
			'class': 'cbi-input-text',
			'value': cfg.url,
			'placeholder': DEFAULT_URL
		});

		var modeSelect = E('select', { 'class': 'cbi-input-select' }, [
			E('option', { 'value': 'embed', 'selected': cfg.open_mode === 'embed' ? 'selected' : null }, [ '页面内嵌（Iframe，推荐）' ]),
			E('option', { 'value': 'new_tab', 'selected': cfg.open_mode === 'new_tab' ? 'selected' : null }, [ '仅新窗口打开（目标禁止嵌入时使用）' ])
		]);

		var sandboxSelect = E('select', { 'class': 'cbi-input-select' }, [
			E('option', { 'value': '0', 'selected': cfg.strict_sandbox !== '1' ? 'selected' : null }, [ '标准模式（推荐，兼容 Turnstile / WebSocket / localStorage）' ]),
			E('option', { 'value': '1', 'selected': cfg.strict_sandbox === '1' ? 'selected' : null }, [ '严格沙箱（sandbox 隔离，仅嵌入不受信任页面时开启）' ])
		]);

		var heightSelect = E('select', { 'class': 'cbi-input-select' }, ALLOWED_HEIGHTS.map(function(item) {
			return E('option', {
				'value': item.value,
				'selected': cfg.height === item.value ? 'selected' : null
			}, [ item.label ]);
		}));

		var hideBarSelect = E('select', { 'class': 'cbi-input-select' }, [
			E('option', { 'value': '0', 'selected': cfg.hide_bar !== '1' ? 'selected' : null }, [ '显示顶部配置栏（默认）' ]),
			E('option', { 'value': '1', 'selected': cfg.hide_bar === '1' ? 'selected' : null }, [ '隐藏顶部配置栏（无缝铺满视图）' ])
		]);

		var hasVantageTopbar = !!document.querySelector('.vt-top-actions');
		if (hasVantageTopbar) {
			var existing = document.getElementById('probe-topbar-toggle');
			if (existing) existing.remove();
			topbarToggleBtn = E('button', {
				'id': 'probe-topbar-toggle',
				'type': 'button',
				'class': 'probe-topbar-pill',
				'title': '展开探针配置栏',
				'click': function() {
					barTemporarilyShown = true;
					syncBarVisibility();
				}
			}, [ '⚙️ 配置栏' ]);
			var topActions = document.querySelector('.vt-top-actions');
			var themeBtn = document.getElementById('vt-theme');
			if (themeBtn && themeBtn.parentNode === topActions) {
				topActions.insertBefore(topbarToggleBtn, themeBtn);
			} else {
				topActions.appendChild(topbarToggleBtn);
			}
		}

		function effectiveHeight() {
			if (cfg.height === 'calc(100vh - 150px)') {
				if (cfg.hide_bar === '1' && !barTemporarilyShown) {
					return 'calc(100vh - var(--top-h, 52px))';
				}
				return 'calc(100vh - 124px)';
			}
			return cfg.height;
		}

		function syncBarVisibility() {
			var shouldHideBar = (cfg.hide_bar === '1') && !barTemporarilyShown;
			if (topBar) topBar.hidden = shouldHideBar;
			if (rootEl) rootEl.classList.toggle('is-bar-hidden', shouldHideBar);
			document.body.classList.toggle('probe-bar-hidden', shouldHideBar);
			if (topbarToggleBtn) topbarToggleBtn.hidden = !shouldHideBar;
			if (floatBar) floatBar.hidden = (!shouldHideBar || hasVantageTopbar);
			var wrap = stageEl.querySelector('.probe-frame-wrap');
			if (wrap && !wrap.classList.contains('is-css-fullscreen')) {
				wrap.style.height = effectiveHeight();
			}
		}

		function saveConfig(next) {
			return callSetConfig(next.url, next.open_mode, next.strict_sandbox, next.height, next.hide_bar).then(function(res) {
				if (!res || !res.ok) {
					ui.addNotification(null, E('p', '保存失败：' + ((res && res.error) || '未知错误')), 'error');
					return false;
				}
				cfg = {
					url: res.url,
					open_mode: res.open_mode,
					strict_sandbox: res.strict_sandbox,
					height: res.height,
					hide_bar: res.hide_bar
				};
				urlInput.value = cfg.url;
				modeSelect.value = cfg.open_mode;
				sandboxSelect.value = cfg.strict_sandbox;
				heightSelect.value = cfg.height;
				hideBarSelect.value = cfg.hide_bar;
				syncBarVisibility();
				return true;
			});
		}

		settingsPanel = E('div', { 'class': 'probe-settings', 'hidden': 'hidden' }, [
			E('div', { 'class': 'probe-grid' }, [
				E('div', { 'class': 'probe-field is-wide' }, [
					E('label', {}, [ '探针监控地址' ]),
					E('div', { 'class': 'probe-input-row' }, [
						urlInput,
						E('button', {
							'type': 'button',
							'class': 'probe-btn',
							'click': function() { urlInput.value = DEFAULT_URL; }
						}, [ '恢复默认地址' ])
					]),
					E('div', { 'class': 'probe-hint' }, [
						'仅支持 http:// 或 https:// 地址。默认：' + DEFAULT_URL
					])
				]),
				E('div', { 'class': 'probe-field' }, [
					E('label', {}, [ '打开方式' ]),
					modeSelect,
					E('div', { 'class': 'probe-hint' }, [
						'浏览器若开启了严格的第三方存储/Cookie 拦截，登录状态在内嵌框架与独立标签页之间相互独立；需跨页保持登录时可使用「新窗口」。'
					])
				]),
				E('div', { 'class': 'probe-field' }, [
					E('label', {}, [ '浏览器安全沙箱' ]),
					sandboxSelect,
					E('div', { 'class': 'probe-hint' }, [
						'标准模式已配置 referrerpolicy="no-referrer" 与剪贴板/全屏权限；开启严格沙箱可能会影响 Cloudflare Turnstile 验证码或 WebSocket。'
					])
				]),
				E('div', { 'class': 'probe-field' }, [
					E('label', {}, [ '嵌入容器高度' ]),
					heightSelect
				]),
				E('div', { 'class': 'probe-field' }, [
					E('label', {}, [ '顶部配置栏' ]),
					hideBarSelect,
					E('div', { 'class': 'probe-hint' }, [
						'隐藏后无缝铺满主区域，可通过 LuCI 顶栏「⚙️ 配置栏」按钮随时唤回。'
					])
				])
			]),
			E('div', { 'class': 'probe-actions' }, [
				E('button', {
					'type': 'button',
					'class': 'probe-btn is-primary',
					'click': function() {
						var nextUrl = String(urlInput.value || '').trim() || DEFAULT_URL;
						if (!parseSafeUrl(nextUrl)) {
							ui.addNotification(null, E('p', '地址无效：仅支持 http:// 或 https:// 协议。'), 'error');
							return;
						}
						barTemporarilyShown = false;
						saveConfig({
							url: nextUrl,
							open_mode: modeSelect.value,
							strict_sandbox: sandboxSelect.value,
							height: heightSelect.value,
							hide_bar: hideBarSelect.value
						}).then(function(ok) {
							if (!ok) return;
							settingsPanel.hidden = true;
							renderStage(true);
							ui.addNotification(null, E('p', '探针配置已保存并立即生效。'), 'info');
						}).catch(function(err) {
							ui.addNotification(null, E('p', '保存配置出错：' + String(err)), 'error');
						});
					}
				}, [ '保存并应用' ]),
				E('button', {
					'type': 'button',
					'class': 'probe-btn',
					'click': function() { settingsPanel.hidden = true; }
				}, [ '收起' ])
			])
		]);

		var openBtn = E('a', {
			'class': 'probe-btn',
			'href': parseSafeUrl(cfg.url) ? cfg.url : '#',
			'target': '_blank',
			'rel': 'noopener noreferrer',
			'referrerpolicy': 'no-referrer'
		}, [ '↗ 新窗口' ]);

		var fsBtn = E('button', {
			'type': 'button',
			'class': 'probe-btn',
			'click': function() {
				var wrap = stageEl.querySelector('.probe-frame-wrap');
				if (!wrap) return;
				if (document.fullscreenElement) {
					document.exitFullscreen();
				} else if (wrap.requestFullscreen) {
					wrap.requestFullscreen().catch(function() {
						wrap.classList.toggle('is-css-fullscreen');
					});
				} else {
					wrap.classList.toggle('is-css-fullscreen');
				}
			}
		}, [ '⛶ 全屏' ]);

		var hideBarBtn = E('button', {
			'type': 'button',
			'class': 'probe-btn',
			'title': '隐藏顶部配置栏（可在 LuCI 顶栏点击「配置栏」唤回）',
			'click': function() {
				barTemporarilyShown = false;
				settingsPanel.hidden = true;
				saveConfig({
					url: cfg.url,
					open_mode: cfg.open_mode,
					strict_sandbox: cfg.strict_sandbox,
					height: cfg.height,
					hide_bar: '1'
				});
			}
		}, [ '🙈 隐藏顶栏' ]);

		document.addEventListener('keydown', function(ev) {
			if (ev.key === 'Escape') {
				var wrap = stageEl.querySelector('.probe-frame-wrap.is-css-fullscreen');
				if (wrap) wrap.classList.remove('is-css-fullscreen');
			}
		});

		function renderAlert(policy) {
			if (!policy || (!policy.title && !policy.detail)) {
				alertBox.hidden = true;
				alertBox.textContent = '';
				return;
			}
			var actionBtns = [];
			if (policy.parsed) {
				actionBtns.push(E('a', {
					'class': 'probe-btn is-primary',
					'href': policy.parsed.href,
					'target': '_blank',
					'rel': 'noopener noreferrer',
					'referrerpolicy': 'no-referrer'
				}, [ '↗ 在新标签页打开' ]));
			}
			if (policy.reason === 'mixed_content' && policy.parsed) {
				var httpLuciUrl = 'http://' + window.location.host + window.location.pathname + window.location.search;
				actionBtns.push(E('a', {
					'class': 'probe-btn',
					'href': httpLuciUrl
				}, [ '改用 HTTP 访问 LuCI' ]));
				var httpsTarget = 'https://' + policy.parsed.host + policy.parsed.pathname + policy.parsed.search + policy.parsed.hash;
				actionBtns.push(E('button', {
					'type': 'button',
					'class': 'probe-btn',
					'click': function() {
						urlInput.value = httpsTarget;
						barTemporarilyShown = true;
						syncBarVisibility();
						settingsPanel.hidden = false;
					}
				}, [ '尝试改配为 HTTPS' ]));
			}

			alertBox.className = 'probe-alert' + (policy.level === 'error' ? ' is-error' : '');
			alertBox.replaceChildren(
				E('div', { 'class': 'probe-alert-title' }, [ policy.title ]),
				E('div', { 'class': 'probe-alert-desc' }, [ policy.detail ]),
				actionBtns.length ? E('div', { 'class': 'probe-alert-actions' }, actionBtns) : E('span')
			);
			alertBox.hidden = false;
		}

		function mountFrame(targetUrl, policy) {
			if (cfg.open_mode === 'new_tab' || !policy.canEmbed) {
				var valid = parseSafeUrl(targetUrl);
				stageEl.replaceChildren(E('div', { 'class': 'probe-empty' }, [
					E('div', { 'style': 'font-size: 28px;' }, [ '📡' ]),
					E('div', { 'style': 'font-weight: 600; font-size: 15px;' }, [
						cfg.open_mode === 'new_tab' ? '当前已设为「仅新窗口打开」模式' : '受浏览器安全策略限制，当前无法内嵌显示'
					]),
					E('div', { 'style': 'font-size: 13px; opacity: 0.78; max-width: 560px;' }, [
						valid ? valid.href : targetUrl
					]),
					E('div', { 'class': 'probe-actions' }, [
						valid ? E('a', {
							'class': 'probe-btn is-primary',
							'href': valid.href,
							'target': '_blank',
							'rel': 'noopener noreferrer',
							'referrerpolicy': 'no-referrer'
						}, [ '↗ 立即打开探针监控' ]) : E('span'),
						E('button', {
							'type': 'button',
							'class': 'probe-btn',
							'click': function() {
								barTemporarilyShown = true;
								syncBarVisibility();
								settingsPanel.hidden = false;
							}
						}, [ '⚙️ 修改配置' ])
					])
				]));
				return;
			}

			var attrs = {
				'class': 'probe-frame',
				'src': targetUrl,
				'title': '探针监控',
				'loading': 'eager',
				'referrerpolicy': 'no-referrer',
				'allow': 'fullscreen; clipboard-read; clipboard-write'
			};
			if (cfg.strict_sandbox === '1') {
				attrs['sandbox'] = 'allow-scripts allow-same-origin allow-forms allow-popups allow-popups-to-escape-sandbox';
			}

			floatBar = E('div', {
				'class': 'probe-float-bar',
				'hidden': (cfg.hide_bar === '1' && !barTemporarilyShown && !hasVantageTopbar) ? null : 'hidden'
			}, [
				E('button', {
					'type': 'button',
					'class': 'probe-float-btn',
					'title': '显示顶部配置栏',
					'click': function() {
						barTemporarilyShown = true;
						syncBarVisibility();
					}
				}, [ '👁 配置栏' ]),
				E('button', {
					'type': 'button',
					'class': 'probe-float-btn',
					'title': '打开探针设置',
					'click': function() {
						barTemporarilyShown = true;
						syncBarVisibility();
						settingsPanel.hidden = false;
					}
				}, [ '⚙️' ])
			]);

			var iframe = E('iframe', attrs);
			var wrap = E('div', {
				'class': 'probe-frame-wrap',
				'style': 'height: ' + effectiveHeight() + '; min-height: 540px;'
			}, [
				E('button', {
					'type': 'button',
					'class': 'probe-btn probe-exit-fs',
					'click': function() { wrap.classList.remove('is-css-fullscreen'); }
				}, [ '退出全屏 (Esc)' ]),
				floatBar,
				iframe
			]);
			stageEl.replaceChildren(wrap);
			syncBarVisibility();
		}

		function renderStage(forceBust) {
			var parsed = parseSafeUrl(cfg.url);
			var safeHref = parsed ? parsed.href : '#';
			urlPill.href = safeHref;
			urlPill.textContent = cfg.url;
			urlPill.title = cfg.url;
			openBtn.href = safeHref;

			if (!parsed) {
				var bad = evaluateSecurity(cfg.url, null);
				badgeEl.className = 'probe-badge is-error';
				badgeEl.textContent = bad.badge;
				renderAlert(bad);
				mountFrame(cfg.url, bad);
				return;
			}

			if (window.location.protocol === 'https:' && parsed.protocol === 'http:') {
				var mc = evaluateSecurity(cfg.url, null);
				badgeEl.className = 'probe-badge is-error';
				badgeEl.textContent = mc.badge;
				renderAlert(mc);
				mountFrame(cfg.url, mc);
				return;
			}

			badgeEl.className = 'probe-badge is-pending';
			badgeEl.textContent = '安全策略检测中…';
			alertBox.hidden = true;

			var frameSrc = cfg.url;
			if (forceBust) {
				var sep = frameSrc.indexOf('?') >= 0 ? '&' : '?';
				frameSrc = frameSrc + sep + '_r=' + Date.now();
			}

			callCheck(cfg.url).then(function(res) {
				var policy = evaluateSecurity(cfg.url, res);
				badgeEl.className = 'probe-badge is-' + policy.level;
				badgeEl.textContent = policy.badge;
				renderAlert(policy);
				mountFrame(frameSrc, policy);
			}).catch(function(err) {
				var fallback = evaluateSecurity(cfg.url, { ok: false, error: String(err) });
				badgeEl.className = 'probe-badge is-warn';
				badgeEl.textContent = fallback.badge;
				renderAlert(fallback);
				mountFrame(frameSrc, fallback);
			});
		}

		topBar = E('div', {
			'class': 'probe-bar',
			'hidden': cfg.hide_bar === '1' ? 'hidden' : null
		}, [
			E('div', { 'class': 'probe-title-wrap' }, [
				E('h2', { 'class': 'probe-title' }, [ '📡 探针监控' ]),
				urlPill,
				badgeEl
			]),
			E('div', { 'class': 'probe-actions' }, [
				E('button', {
					'type': 'button',
					'class': 'probe-btn',
					'click': function() { renderStage(true); }
				}, [ '🔄 刷新' ]),
				fsBtn,
				openBtn,
				E('button', {
					'type': 'button',
					'class': 'probe-btn',
					'click': function() { settingsPanel.hidden = !settingsPanel.hidden; }
				}, [ '⚙️ 配置' ]),
				hideBarBtn
			])
		]);

		rootEl = E('div', { 'id': 'probe-root' }, [
			topBar,
			settingsPanel,
			alertBox,
			stageEl
		]);

		syncBarVisibility();
		renderStage(false);
		return rootEl;
	}
});
