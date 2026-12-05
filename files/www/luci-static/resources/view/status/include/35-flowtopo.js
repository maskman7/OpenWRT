'use strict';
'require baseclass';
'require fs';

/*
 * 概览卡片：终端拓扑 × 接口吞吐（A + C 合并版）
 * 数据源：
 *   /proc/net/dev        各接口累计 rx/tx 字节（速率由两次轮询差值算出）
 *   /tmp/dhcp.leases     内网在线终端（mac / ip / 主机名）
 * 说明：单机速率依赖 conntrack 租户计数，本卡片不做单机速率，只列在线终端；
 *       接口聚合速率与累计流量来自内核计数。
 *
 * 挂接方式：本卡片除返回给标准 include 容器外，还通过 id 固定的区块直接
 * 插到 #view 最前，并用 MutationObserver 在视图被重建后补回（与主题自带
 * nftflow 流程图同一套存活机制），避免被概览视图的容器管线隐藏或被
 * 自带防火墙规则长链挤到页面底部。
 */

function fmtBitrate(bps) {
	bps = Number(bps) || 0;
	if (bps >= 1e6) return (bps / 1e6).toFixed(1) + ' Mbps';
	if (bps >= 1e3) return (bps / 1e3).toFixed(1) + ' Kbps';
	return Math.round(bps) + ' bps';
}

function fmtBytes(n) {
	n = Number(n) || 0;
	if (n >= 1 << 30) return (n / (1 << 30)).toFixed(2) + ' GiB';
	if (n >= 1 << 20) return (n / (1 << 20)).toFixed(1) + ' MiB';
	if (n >= 1 << 10) return (n / (1 << 10)).toFixed(1) + ' KiB';
	return n + ' B';
}

function parseDevs(text) {
	var out = [];
	String(text || '').split('\n').forEach(function(line) {
		var m = line.match(/^\s*([^:]+):\s*(.*)$/);
		if (!m) return;
		var name = m[1].trim();
		if (name === 'lo') return;
		var f = m[2].trim().split(/\s+/);
		out.push({ name: name, rx: +f[0] || 0, tx: +f[8] || 0 });
	});
	return out;
}

function parseLeases(text) {
	var out = [];
	String(text || '').split('\n').forEach(function(line) {
		var f = line.trim().split(/\s+/);
		if (f.length < 3) return;
		out.push({ mac: f[0], ip: f[1], host: f[2] });
	});
	return out;
}

function ifMeta(name) {
	if (/^wan/.test(name)) return _('WAN, public / IPv6');
	if (name === 'br-lan') return '192.168.18.254';
	if (/^zt/.test(name)) return 'ZeroTier';
	if (/^docker/.test(name)) return _('Docker bridge');
	if (/^wg/.test(name)) return 'WireGuard';
	return '';
}

/* 上一次轮询的计数，用于算差值速率；模块实例在多次轮询间复用 */
var prev = {};

function rateBar(dir, rateMbps) {
	var pct = Math.min(100, Math.round(rateMbps));
	var cls = dir === 'dn' ? 'ft-bar-dn' : 'ft-bar-up';
	return E('div', { 'class': 'ft-rate' }, [
		E('span', { 'class': 'ft-rate-lab' }, dir === 'dn' ? '↓' : '↑'),
		E('div', { 'class': 'ft-bar' }, [ E('i', { 'class': cls, 'style': 'width:' + pct + '%' }) ]),
		E('span', { 'class': 'ft-rate-val' }, fmtBitrate(rateMbps * 1e6))
	]);
}

function clientsNode(clients) {
	var rows = clients.map(function(c) {
		return E('div', { 'class': 'ft-client' }, [
			E('div', { 'class': 'ft-client-top' }, [
				E('span', { 'class': 'ft-client-name' }, c.host),
				E('span', { 'class': 'ft-client-ip' }, c.ip)
			]),
			E('div', { 'class': 'ft-client-mac' }, c.mac)
		]);
	});
	if (!rows.length)
		rows = [ E('div', { 'class': 'ft-empty' }, _('No online clients')) ];

	return E('div', { 'class': 'ft-node' }, [
		E('div', { 'class': 'ft-node-title' }, _('LAN clients')),
		E('div', { 'class': 'ft-node-meta' }, 'br-lan · 192.168.18.0/24'),
		E('div', { 'class': 'ft-clients' }, rows)
	]);
}

function routerNode(spurs) {
	var lanes = [
		[ _('Input to host'), 'PREROUTING → input' ],
		[ _('Forward'), 'PREROUTING → forward' ],
		[ _('Output from host'), 'output → POSTROUTING' ]
	].map(function(l) {
		return E('div', { 'class': 'ft-lane' }, [
			E('span', { 'class': 'ft-lane-badge' }, l[0]),
			E('span', { 'class': 'ft-lane-hook' }, l[1])
		]);
	});

	var spurRows = spurs.map(function(s) {
		return E('div', { 'class': 'ft-spur' }, [
			E('div', { 'class': 'ft-spur-top' }, [
				E('span', { 'class': 'ft-spur-name' }, s.name),
				E('span', { 'class': 'ft-spur-spd' }, fmtBitrate(s.rxRate * 1e6) + ' / ' + fmtBitrate(s.txRate * 1e6))
			]),
			rateBar('dn', s.rxRate),
			rateBar('up', s.txRate)
		]);
	});

	return E('div', { 'class': 'ft-router' }, [
		E('div', { 'class': 'ft-router-title' }, 'ER1 · MaskMan7WRT'),
		E('div', { 'class': 'ft-lanes' }, lanes),
		E('div', { 'class': 'ft-spurs' }, spurRows)
	]);
}

function wanNode(wan) {
	if (!wan)
		return E('div', { 'class': 'ft-node' }, [ E('div', { 'class': 'ft-node-title' }, _('Internet')) ]);

	return E('div', { 'class': 'ft-node' }, [
		E('div', { 'class': 'ft-node-title' }, _('Internet')),
		E('div', { 'class': 'ft-node-meta' }, 'wan · 公网 / IPv6'),
		E('div', { 'class': 'ft-wan-big' }, [
			E('div', { 'class': 'ft-wan-dn' }, fmtBitrate(wan.rxRate * 1e6)),
			E('div', { 'class': 'ft-wan-up' }, fmtBitrate(wan.txRate * 1e6)),
			E('div', { 'class': 'ft-wan-cum' }, '↓ ' + fmtBytes(wan.rx) + ' · ↑ ' + fmtBytes(wan.tx))
		])
	]);
}

var FT_CSS = [
	'.ft-card{display:flex;flex-direction:column;gap:16px}',
	'.ft-grid{display:grid;grid-template-columns:1.3fr auto 1.4fr auto 1fr;gap:12px;align-items:stretch}',
	'.ft-node{border:1.5px solid #e2e8f0;border-radius:14px;padding:14px;background:#fff;display:flex;flex-direction:column}',
	'.ft-node-title{font-weight:600;font-size:14px}',
	'.ft-node-meta{font-size:12px;color:#64748b;margin-top:2px}',
	'.ft-clients{display:flex;flex-direction:column;gap:8px;margin-top:10px}',
	'.ft-client{border:1px solid #e2e8f0;border-radius:10px;padding:9px 11px}',
	'.ft-client-top{display:flex;justify-content:space-between;align-items:baseline;margin-bottom:2px}',
	'.ft-client-name{font-weight:600;font-size:13px}',
	'.ft-client-ip{font-family:monospace;font-size:11px;color:#64748b}',
	'.ft-client-mac{font-family:monospace;font-size:11px;color:#94a3b8}',
	'.ft-empty{font-size:12px;color:#94a3b8;padding:8px}',
	'.ft-arrow{display:flex;flex-direction:column;align-items:center;justify-content:center;gap:3px;font-size:11px;color:#64748b;font-family:monospace}',
	'.ft-arrow .ft-line{width:30px;height:2px;background:#94a3b8;position:relative}',
	'.ft-arrow .ft-line.r::after{content:"";position:absolute;right:-1px;top:-4px;border:5px solid transparent;border-left-color:#94a3b8}',
	'.ft-arrow .ft-line.l::after{content:"";position:absolute;left:-1px;top:-4px;border:5px solid transparent;border-right-color:#94a3b8}',
	'.ft-router{border:1.5px solid #cbd5e1;border-radius:16px;background:#f8fafc;padding:14px;display:flex;flex-direction:column}',
	'.ft-router-title{font-weight:700;font-size:14px;text-align:center;margin-bottom:10px}',
	'.ft-lanes{display:flex;flex-direction:column;gap:8px}',
	'.ft-lane{display:flex;align-items:center;gap:8px;font-size:12px}',
	'.ft-lane-badge{flex:0 0 72px;text-align:center;border-radius:8px;padding:5px 0;font-weight:600;background:#eff6ff;color:#2563eb}',
	'.ft-lane-hook{font-family:monospace;font-size:11px;color:#64748b}',
	'.ft-spurs{display:flex;flex-direction:column;gap:8px;margin-top:12px}',
	'.ft-spur{border:1px dashed #cbd5e1;border-radius:10px;padding:8px 10px}',
	'.ft-spur-top{display:flex;justify-content:space-between;font-size:12px;margin-bottom:5px}',
	'.ft-spur-name{font-weight:600}',
	'.ft-spur-spd{font-family:monospace;font-size:11px;color:#64748b}',
	'.ft-rate{display:grid;grid-template-columns:30px 1fr 76px;align-items:center;gap:8px;font-family:monospace;font-size:11px;margin-top:3px}',
	'.ft-rate-lab{color:#64748b}',
	'.ft-bar{height:7px;border-radius:999px;background:#eef2f7;overflow:hidden}',
	'.ft-bar i{display:block;height:100%;border-radius:999px}',
	'.ft-bar-dn{background:#2563eb}',
	'.ft-bar-up{background:#16a34a}',
	'.ft-rate-val{text-align:right}',
	'.ft-wan-big{margin-top:auto;padding-top:10px}',
	'.ft-wan-dn{font-family:monospace;font-size:18px;font-weight:700;color:#2563eb}',
	'.ft-wan-up{font-family:monospace;font-size:18px;font-weight:700;color:#16a34a}',
	'.ft-wan-cum{font-family:monospace;font-size:11px;color:#64748b;margin-top:4px}',
	'.ft-table{width:100%;border-collapse:collapse;font-size:13px}',
	'.ft-table th{text-align:left;font-size:12px;color:#64748b;font-weight:500;padding:8px 10px;border-bottom:1px solid #e2e8f0}',
	'.ft-table td{padding:11px 10px;border-bottom:1px solid #e2e8f0;vertical-align:middle}',
	'.ft-table tr:last-child td{border-bottom:none}',
	'.ft-if-name{font-weight:600}',
	'.ft-if-meta{font-family:monospace;font-size:11px;color:#64748b}',
	'.ft-if-cum{font-family:monospace;font-size:12px}',
	'@media(max-width:860px){.ft-grid{grid-template-columns:1fr}.ft-arrow{transform:rotate(90deg)}}'
].join('\n');

var SECTION_ID = 'ft-topo-section';
var latestCard = null;
var observer = null;

function buildCard(devText, leaseText) {
	var devs = parseDevs(devText);
	var clients = parseLeases(leaseText);

	/* 速率 = 两次轮询字节差值 / 时间差 */
	var now = Date.now() / 1000;
	devs.forEach(function(d) {
		var old = prev[d.name];
		var dt = 5, drx = 0, dtx = 0;
		if (old) {
			dt = Math.max(1, now - old.t);
			drx = Math.max(0, d.rx - old.rx);
			dtx = Math.max(0, d.tx - old.tx);
		}
		d.rxRate = drx * 8 / dt / 1e6; /* Mbps */
		d.txRate = dtx * 8 / dt / 1e6;
	});
	prev = {};
	devs.forEach(function(d) { prev[d.name] = { t: now, rx: d.rx, tx: d.tx }; });

	var byName = {};
	devs.forEach(function(d) { byName[d.name] = d; });

	var wan = byName['wan'] || byName['wan6'] || devs.find(function(d) { return /^wan/.test(d.name); });
	var spurs = devs.filter(function(d) { return /^(zt|docker|wg)/.test(d.name); });

	var topo = E('div', { 'class': 'ft-grid' }, [
		clientsNode(clients),
		E('div', { 'class': 'ft-arrow' }, [ E('div', { 'class': 'ft-line l' }), 'LAN', E('div', { 'class': 'ft-line r' }) ]),
		routerNode(spurs),
		E('div', { 'class': 'ft-arrow' }, [ E('div', { 'class': 'ft-line l' }), 'WAN', E('div', { 'class': 'ft-line r' }) ]),
		wanNode(wan)
	]);

	var tableNames = ['wan', 'wan6', 'br-lan'].concat(spurs.map(function(s) { return s.name; }))
		.filter(function(v, i, a) { return a.indexOf(v) === i; });

	var tableRows = tableNames.map(function(name) {
		var d = byName[name];
		if (!d) return null;
		return E('tr', {}, [
			E('td', {}, E('div', { 'class': 'ft-if-name' }, d.name)),
			E('td', {}, E('div', { 'class': 'ft-if-meta' }, ifMeta(d.name))),
			E('td', {}, [ rateBar('dn', d.rxRate), rateBar('up', d.txRate) ]),
			E('td', {}, E('div', { 'class': 'ft-if-cum' }, '↓ ' + fmtBytes(d.rx) + ' · ↑ ' + fmtBytes(d.tx)))
		]);
	}).filter(Boolean);

	var table = E('table', { 'class': 'ft-table' }, [
		E('thead', {}, E('tr', {}, [
			E('th', {}, _('Interface')),
			E('th', {}, _('Note')),
			E('th', {}, _('Rate ↓ / ↑')),
			E('th', {}, _('Total'))
		])),
		E('tbody', {}, tableRows)
	]);

	return E('div', { 'class': 'ft-card' }, [ topo, table ]);
}

function attachSection() {
	var view = document.getElementById('view');
	if (!view || !latestCard) return;

	var sec = document.getElementById(SECTION_ID);
	if (!sec) {
		sec = E('div', { 'class': 'cbi-section', 'id': SECTION_ID }, [
			E('div', { 'class': 'cbi-title' }, [ E('h3', {}, _('Traffic topology')) ])
		]);
		/* 插到 #view 最前：避免被概览自带的防火墙规则长链（上万像素）挤到页面底部 */
		view.insertBefore(sec, view.firstChild);
	}

	var old = sec.querySelector('.ft-card');
	if (old !== latestCard) {
		if (old) old.remove();
		sec.appendChild(latestCard);
	}
}

function watchView() {
	if (observer || typeof MutationObserver !== 'function') return;
	var view = document.getElementById('view');
	if (!view) return;
	observer = new MutationObserver(function() { attachSection(); });
	observer.observe(view, { childList: true, subtree: true });
}

return baseclass.extend({
	title: _('Traffic topology'),

	load: function() {
		return Promise.all([
			fs.trimmed('/proc/net/dev').catch(function() { return ''; }),
			fs.trimmed('/tmp/dhcp.leases').catch(function() { return ''; })
		]);
	},

	render: function(results) {
		if (!document.getElementById('ft-style'))
			document.head.appendChild(E('style', { 'id': 'ft-style' }, FT_CSS));

		latestCard = buildCard(results ? results[0] : '', results ? results[1] : '');

		/* 直接挂到 #view；视图重建后由 observer 补回 */
		attachSection();
		watchView();
		setTimeout(attachSection, 80);
		setTimeout(attachSection, 500);

		/* 兼容标准 include 容器管线：返回卡片，由容器决定是否展示 */
		return latestCard;
	}
});
