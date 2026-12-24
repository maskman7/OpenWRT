#!/bin/sh
# AdGuardHome ⇄ dnsmasq 的 53 端口分工自愈
#
# 规则：
#   1. /etc/adguardhome/adguardhome.yaml 存在（AGH 已完成配置）→ AGH 占 53，dnsmasq 退到 5353
#   2. yaml 不存在（刚刷机、AGH 还没做首次向导）→ dnsmasq 继续占 53，绝不让全家断解析
#   3. AGH 在 53 上 90 秒内没应答 → 自动把 dnsmasq 退回 53，并停掉 AGH（宁可无去广告，不可无网）
#
# 由 /etc/init.d/agh-dns-split 在每次开机调用。

YAML=/etc/adguardhome/adguardhome.yaml
DNSMASQ_CFG=dhcp.@dnsmasq[0]
PORT=5353

log() { logger -t agh-dns-split "$*"; }

uci_get_port() { uci -q get "$DNSMASQ_CFG.port"; }

set_dnsmasq_port() {
	[ "$(uci_get_port)" = "$1" ] && return 0
	uci -q set "$DNSMASQ_CFG.port=$1"
	uci -q commit dhcp
	/etc/init.d/dnsmasq restart >/dev/null 2>&1
	log "dnsmasq 端口已切换到 $1"
}

revert_to_dnsmasq() {
	set_dnsmasq_port 53
	/etc/init.d/adguardhome stop >/dev/null 2>&1
}

if [ ! -x /usr/bin/AdGuardHome ]; then
	log "未安装 AdGuardHome，dnsmasq 保持 53"
	exit 0
fi

if [ ! -f "$YAML" ]; then
	# 兼容：旧固件可能已经把 dnsmasq 挪到 5353，但 AGH 配置又没有 → 必须退回，否则断解析
	set_dnsmasq_port 53
	log "AGH 尚未完成配置（缺 $YAML），dnsmasq 保持 53；浏览器打开 http://<路由器IP>:3000 做一次向导即可"
	exit 0
fi

# 有配置：让 AGH 接管 53
set_dnsmasq_port "$PORT"
/etc/init.d/adguardhome enable >/dev/null 2>&1
/etc/init.d/adguardhome running || /etc/init.d/adguardhome start >/dev/null 2>&1

i=0
while [ "$i" -lt 18 ]; do
	sleep 5
	if nslookup baidu.com 127.0.0.1 >/dev/null 2>&1; then
		log "AGH 已接管 53，解析正常（dnsmasq 在 $PORT）"
		exit 0
	fi
	i=$((i + 1))
done

log "AGH 在 53 上 90 秒无应答，回退 dnsmasq 到 53 并停用 AGH"
revert_to_dnsmasq
exit 0
