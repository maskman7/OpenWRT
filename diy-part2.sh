#!/bin/bash
# DIY 脚本 part2：feeds 安装完成、make defconfig 之前执行。

# 1. 默认管理 IP -> 192.168.18.254
sed -i 's/192.168.1.1/192.168.18.254/g' package/base-files/files/bin/config_generate

# 2. 主机名 -> MaskMan7WRT（openwrt 默认主机名为 OpenWrt）
sed -i "s/hostname='OpenWrt'/hostname='MaskMan7WRT'/g" package/base-files/files/bin/config_generate

# 3. 默认主题 -> maofan（vantage 保留在主题列表中可切换）、默认语言 -> 简体中文
#    （写入 uci-defaults，首启自动生效；maofan 包的 30-luci-theme-maofan 仅注册主题不激活）
mkdir -p package/base-files/files/etc/uci-defaults
cat > package/base-files/files/etc/uci-defaults/99-default-theme <<'EOF'
#!/bin/sh
uci -q set luci.main.mediaurlbase=/luci-static/maofan
uci -q set luci.main.lang=zh_cn
uci -q commit luci
EOF
chmod +x package/base-files/files/etc/uci-defaults/99-default-theme

# 3b. Docker 加速器（首启写入 dockerd uci；国内直连 Docker Hub 超时，需走镜像源）
cat > package/base-files/files/etc/uci-defaults/99-docker-mirror <<'EOF'
#!/bin/sh
[ -f /etc/config/dockerd ] || exit 0
uci -q delete dockerd.globals.registry_mirrors
uci -q add_list dockerd.globals.registry_mirrors='https://docker.m.daocloud.io'
uci -q add_list dockerd.globals.registry_mirrors='https://docker.1ms.run'
uci -q commit dockerd
exit 0
EOF
chmod +x package/base-files/files/etc/uci-defaults/99-docker-mirror

# 4. 概览页移除"系统信息"卡片（10_system.js）
STATUS_INC="feeds/luci/modules/luci-mod-status/htdocs/luci-static/resources/view/status/include"
rm -f "$STATUS_INC/10_system.js"
find feeds package -type f -name '10_system.js' -path '*view/status/include*' -delete
echo "[part2] 10_system.js 残留数量: $(find feeds package -type f -name '10_system.js' -path '*view/status/include*' | wc -l)"

# 5. iStore 链由 feeds install -a 自动链接（part1 已接 istore feed，.config 已勾 store 链）；
#    无需在此手动 feeds install 兜底。官方 luci-app-package-manager 共存作兜底。

# 6. 首启清理运行时无效第三方 apk 源：
#    part1 克隆 vantage/alist/mosdns 源码仅用于编译进固件；官方 snapshot 仓库没有对应
#    aarch64_cortex-a53/<feed>/packages.adb 目录，运行时 apk update 会对这三行报 EOF/404。
#    已编入固件的包不受影响，这里只把 distfeeds.list 里的第三方源行删掉。
cat > package/base-files/files/etc/uci-defaults/99-remove-thirdparty-feeds <<'EOF'
#!/bin/sh
F=/etc/apk/repositories.d/distfeeds.list
[ -f "$F" ] || exit 0
sed -i -E '\#/(alist|mosdns|vantage)/packages\.adb#d' "$F"
exit 0
EOF
chmod +x package/base-files/files/etc/uci-defaults/99-remove-thirdparty-feeds

# 7. iStore（B 方案）：去掉 luci-app-store 对 GNU tar 的硬依赖，改用 busybox tar。
#    store 脚本仅用 tar -c/-czf/-zxf/-xz/-C，busybox tar 均可替代；GNU tar 不编入，
#    避免 master apk 构建下 tar 未被 defconfig 选中而把 store 连带剔除。
STORE_MK="$(find feeds package/feeds -path '*luci-app-store/Makefile' 2>/dev/null | head -n1)"
if [ -n "$STORE_MK" ]; then
	sed -i 's/ +tar//' "$STORE_MK"
	echo "[part2] store Makefile 去 tar 依赖: $STORE_MK"
	# 注意：Makefile 赋值是 LUCI_DEPENDS:=（:=），正则勿写成 LUCI_DEPENDS=；
	# 诊断 grep 加 || true，避免在 bash -e(errexit) 下无匹配返回 1 终止整个 part2。
	grep '^LUCI_DEPENDS' "$STORE_MK" || true
else
	echo "[part2] 警告: 未找到 luci-app-store/Makefile，istore feed 可能未拉取，store 将不编入。"
fi

# 8. luci-app-diskman（磁盘管理面板）：依赖 exfat-mkfs / exfat-fsck。
#    注意：master 中这两个包的“源码包”已由 exfat-utils 换成 exfatprogs，但**子包名未变**
#    （exfatprogs 只是 PKG_NAME，实际只产出 exfat-mkfs/exfat-fsck 两个包，没有 exfatprogs 包）。
#    因此原依赖有效，切勿替换成 +exfatprogs —— build-17 曾因此报
#    "dependency on 'exfatprogs', which does not exist" 导致 package/install 失败。
DISKMAN_MK="$(find feeds package/feeds -path '*luci-app-diskman/Makefile' 2>/dev/null | head -n1)"
if [ -n "$DISKMAN_MK" ]; then
	echo "[part2] diskman 面板就位（沿用上游 exfat-mkfs/exfat-fsck 依赖）: $DISKMAN_MK"
	grep 'exfat-mkfs' "$DISKMAN_MK" || true
else
	echo "[part2] 警告: 未找到 luci-app-diskman/Makefile，diskman feed 可能未拉取，磁盘管理将不编入。"
fi

# 9. 下载机（aria2 + AriaNg）：确保内置服务脚本可执行，并做存在性诊断。
#    files/ 已在 workflow 早期 mv 成 openwrt/files，所以此处用相对路径 files/...
ARIA2_INIT="files/etc/init.d/aria2"
ARIA2_HOTPLUG="files/etc/hotplug.d/block/90-usb-downloads"
ARIA2_DEFAULTS="files/etc/uci-defaults/96-usb-downloads"
ARIA2_SECRET="files/etc/uci-defaults/97-aria2-secret"
ARIA2_CONF="files/etc/aria2.conf"
if [ -f "$ARIA2_INIT" ]; then
	chmod 0755 "$ARIA2_INIT" "$ARIA2_HOTPLUG" "$ARIA2_DEFAULTS" "$ARIA2_SECRET" 2>/dev/null || true
	echo "[part2] aria2 下载机脚本就位"
	ls -l "$ARIA2_INIT" "$ARIA2_HOTPLUG" "$ARIA2_DEFAULTS" "$ARIA2_SECRET" 2>/dev/null || true
else
	echo "[part2] 警告: 未找到 $ARIA2_INIT，aria2 将只有二进制、没有开机服务"
fi
grep -q 'CONFIG_PACKAGE_aria2=y' .config && echo "[part2] aria2 已勾选" || echo "[part2] 警告: .config 未勾选 aria2"
grep -q 'CONFIG_PACKAGE_ariang=y' .config && echo "[part2] ariang 已勾选" || echo "[part2] 警告: .config 未勾选 ariang"
if grep -q 'rpc-secret=' "$ARIA2_CONF" 2>/dev/null; then
	echo "[part2] aria2 口令策略：留空占位，首启随机生成"
else
	echo "[part2] 警告: 未找到 files/etc/aria2.conf 的 rpc-secret 行"
fi

# 10. 下载机（二）：qBittorrent 原生编入
#     workflow 只把 files/ 与 .config 搬进 openwrt 构建树，仓库里的 package/ 必须自己同步，
#     否则 vendor 包不会参与编译（build-22 就栽在这一步）。
VENDOR_SRC="${GITHUB_WORKSPACE:-$(pwd)/..}/package"
if [ -d "$VENDOR_SRC" ]; then
	for d in "$VENDOR_SRC"/*/; do
		[ -d "$d" ] || continue
		name=$(basename "$d")
		case "$name" in
			qt6base|qt6tools|libdouble-conversion|qbittorrent-enhanced-edition|maofan-data|maofan-stun|luci-app-maofan|luci-theme-maofan)
				rm -rf "package/$name"
				cp -a "$d" "package/$name"
				echo "[part2] vendor 包已同步: $name"
				;;
		esac
	done
else
	echo "[part2] 警告: 未找到 vendor 包目录 $VENDOR_SRC"
fi

# 官方 feeds 默认已带 video 源（openwrt/video），里面有一套自己的 Qt6：
#   qt6base / qt6tools / libdouble-conversion / qt6quick / qt6shadertools / qt6svg / qt6translations
# 它和 vendor 包同名冲突，且它的 qt6base 写死 -DFEATURE_sql=OFF（qBittorrent 必须要 Qt6Sql，用不了）。
# 摘掉这些软链，让 vendor 版成为唯一实现。
for pkg in qt6base qt6tools libdouble-conversion qt6quick qt6shadertools qt6svg qt6translations; do
	if [ -e "package/feeds/video/$pkg" ]; then
		rm -rf "package/feeds/video/$pkg"
		echo "[part2] 已屏蔽 video feed 的 $pkg"
	fi
done

# cp -a 保留了源码旧 mtime，OpenWrt 增量扫描会认定目录没变而跳过，导致新包压根不注册
# （build-23 就是这么丢的：libQt6Core 等符号全部 "does not exist"）。这里强制全量重扫。
find package/qt6base package/qt6tools package/libdouble-conversion package/qbittorrent-enhanced-edition package/maofan-data package/maofan-stun package/luci-app-maofan package/luci-theme-maofan -type f -exec touch {} +
rm -f tmp/.packageinfo tmp/.packagedeps tmp/.config-package.in tmp/.config-feeds.in
rm -rf tmp/info
echo "[part2] 已清理扫描缓存，vendor 包将重新注册"

#     以下为自检：符号/依赖不对立即中止，避免白编 6 小时
if [ -f package/qbittorrent-enhanced-edition/Makefile ]; then
	echo "[part2] qbittorrent vendor 包就位"
else
	echo "[part2] 错误: 缺少 package/qbittorrent-enhanced-edition/Makefile"
	exit 1
fi
for sym in qbittorrent-enhanced-edition libQt6Core libQt6Network libQt6Sql libQt6Xml libdouble-conversion; do
	if grep -q "^CONFIG_PACKAGE_$sym=y" .config; then
		echo "[part2] 已勾选 $sym"
	else
		echo "[part2] 错误: .config 未勾选 $sym"
		exit 1
	fi
done

# MaoFan 主题/仪表盘自检：四个 vendor 包就位且 .config 已勾选
for mp in maofan-data maofan-stun luci-app-maofan luci-theme-maofan; do
	if [ ! -f "package/$mp/Makefile" ]; then
		echo "[part2] 错误: 缺少 package/$mp/Makefile"
		exit 1
	fi
done
for sym in maofan-data maofan-stun luci-app-maofan luci-theme-maofan; do
	if grep -q "^CONFIG_PACKAGE_$sym=y" .config; then
		echo "[part2] 已勾选 $sym"
	else
		echo "[part2] 错误: .config 未勾选 $sym"
		exit 1
	fi
done
# ---- nlbwmon（服务 → 带宽监控）面板卡死修复 ----
# 根因：luci-app-nlbwmon 的显示页在 load() 里用 Promise.all 等四份数据，其中 loadOUI()
# 写死从 https://raw.githubusercontent.com/jow-/oui-database/master/oui.json 拉厂商库。
# 国内网络该请求不是报错而是挂起，L.resolveDefault 只兜显式异常兜不住“永不返回”，
# 结果 Promise.all 永不完成、视图一直停在「加载视图中…」，看起来就像菜单根本不存在。
# 处理：把 OUI 库随固件发布到 /www/luci-static/resources/view/nlbw/oui.json（见 files/），
# 再把源码里的 URL 改成同源相对路径；改不成立即中止，避免白编。
NLBW_JS=$(find feeds -path '*luci-app-nlbwmon*' -name display.js -path '*view/nlbw*' 2>/dev/null | head -n1)
if [ -n "$NLBW_JS" ]; then
	sed -i 's#https://raw\.githubusercontent\.com/jow-/oui-database/master/oui\.json#/luci-static/resources/view/nlbw/oui.json#g' "$NLBW_JS"
	if grep -q 'raw.githubusercontent.com/jow-/oui-database' "$NLBW_JS"; then
		echo "[part2] 错误: nlbwmon display.js 的 OUI 外链未替换成功: $NLBW_JS"
		exit 1
	fi
	if ! grep -q "/luci-static/resources/view/nlbw/oui.json" "$NLBW_JS"; then
		echo "[part2] 错误: nlbwmon display.js 未指向本地 OUI 库: $NLBW_JS"
		exit 1
	fi
	echo "[part2] nlbwmon OUI 库已改为本地同源: $NLBW_JS"
else
	echo "[part2] 错误: 未找到 luci-app-nlbwmon 的 view/nlbw/display.js（feed 结构变了？）"
	exit 1
fi
if [ ! -s files/www/luci-static/resources/view/nlbw/oui.json ]; then
	echo "[part2] 错误: 缺少 files/www/luci-static/resources/view/nlbw/oui.json"
	exit 1
fi
echo "[part2] 本地 OUI 库就位: $(wc -c < files/www/luci-static/resources/view/nlbw/oui.json) 字节"

if grep -q 'krb5' package/qt6base/Makefile; then
	echo "[part2] 错误: qt6base 仍依赖 krb5，OpenWrt 源里没有该包"
	exit 1
else
	echo "[part2] qt6base 已去除 krb5 依赖"
fi

# ---- 持久化 overlay：给 jdcloud_re-cs-07 设备定义补 f2fs 工具链（对齐 link_nn6000-v1）----
# 根因：rootdisk 在 rootfs 分区尾部建内嵌 overlay，空闲 >100MB 自动选 f2fs；
# 此前固件缺 f2fs-tools/kmod-fs-f2fs，mkfs.f2fs 缺失导致首次格式化失败，回退 tmpfs 重启清空。
# 这里把两个包写进设备 DEVICE_PACKAGES（上游标准位置）；.config 同时有显式勾选兜底。
IPQ60XX_MK="target/linux/qualcommax/image/ipq60xx.mk"
if [ -f "$IPQ60XX_MK" ]; then
	awk '
		/^define Device\/jdcloud_re-cs-07/ { inblk=1 }
		inblk && /^[ \t]*DEVICE_PACKAGES/ && !/f2fs-tools/ {
			$0 = $0 " kmod-fs-f2fs f2fs-tools"
		}
		/^endef/ { inblk=0 }
		{ print }
	' "$IPQ60XX_MK" > "$IPQ60XX_MK.tmp" && mv "$IPQ60XX_MK.tmp" "$IPQ60XX_MK"
	echo "[part2] jdcloud_re-cs-07 DEVICE_PACKAGES 已补 f2fs 工具链"
	grep -A9 "define Device/jdcloud_re-cs-07" "$IPQ60XX_MK" | grep DEVICE_PACKAGES || true
else
	echo "[part2] 警告: 未找到 $IPQ60XX_MK，f2fs 设备定义补丁跳过（.config 勾选仍生效）"
fi

exit 0
