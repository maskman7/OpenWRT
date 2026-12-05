module("luci.controller.qbittorrent", package.seeall)

-- qBittorrent-Enhanced-Edition 为原生 nox 后台，自带独立 WebUI（:8080），
-- 没有内置 LuCI 面板；这里只在「服务」菜单注册一个入口，点击跳转到其 WebUI。

function index()
	if luci.sys.call("test -f /etc/config/qbittorrent") ~= 0 then
		return
	end

	entry({"admin", "services", "qbittorrent"}, call("open_qbt"), _("qBittorrent"), 85)
end

function open_qbt()
	local ip = luci.sys.exec("uci get network.lan.ipaddr 2>/dev/null")
	ip = ip:gsub("%s+", "")
	-- 兼容 CIDR 写法（如 192.168.18.254/24）：去掉掩码段，避免拼进 URL 路径
	ip = ip:gsub("/.*$", "")
	if ip == "" then
		ip = "192.168.18.254"
	end

	local port = luci.sys.exec("uci get qbittorrent.http_port 2>/dev/null")
	port = port:gsub("%s+", "")
	if port == "" then
		port = "8080"
	end

	local url = "http://" .. ip .. ":" .. port .. "/"

	luci.http.prepare_content("text/html; charset=utf-8")
	luci.http.write([[<!DOCTYPE html><html><head><meta charset="utf-8">]])
	luci.http.write('<meta http-equiv="refresh" content="0;url=' .. url .. '">')
	luci.http.write([[<title>qBittorrent</title>]])
	luci.http.write([[<style>body{font-family:system-ui,sans-serif;padding:2em;color:#1e293b}a{color:#2563eb}</style>]])
	luci.http.write([[</head><body>]])
	luci.http.write("<p>正在打开 qBittorrent WebUI…</p>")
	luci.http.write('<p><a href="' .. url .. '" target="_blank" rel="noopener">' .. url .. "</a></p>")
	luci.http.write([[</body></html>]])
end
