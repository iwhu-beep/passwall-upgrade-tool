#!/bin/sh
# Passwall 升级工具增强版 - 一键安装脚本
# 用法：打开 LuCI 的 TTYD 终端（或 SSH），把本文件全部内容复制粘贴进去回车执行一次即可
# 功能：升级到最新版 / 安装指定版本 / 镜像源切换 / 自动升级开关 / 服务控制 / 组件版本一览 / 升级历史 / 升级前自动备份

# 0. 移除无效的 SourceForge 软件源
sed -i '/passwall_luci/d' /etc/opkg/customfeeds.conf 2>/dev/null

# 1. 主脚本
cat > /usr/bin/passwall_upgrade.sh << 'SCR'
#!/bin/sh
LOG=/tmp/passwall_upgrade.log
CONF=/etc/passwall_upgrade.conf
HIST=/etc/passwall_upgrade_history
MARK=/tmp/passwall_upgrade_running
MIRROR=""

[ -f "$CONF" ] && . "$CONF"

log() { echo "$@" >> "$LOG"; }

get_latest_tag() {
  local t
  t=$(curl -s -A "Mozilla/5.0" --connect-timeout 10 "https://api.github.com/repos/Openwrt-Passwall/openwrt-passwall/releases/latest" | grep -o '"tag_name":"[^"]*"' | head -1 | cut -d'"' -f4)
  if [ -z "$t" ]; then
    t=$(curl -s -L -A "Mozilla/5.0" -o /dev/null -w "%{url_effective}" --connect-timeout 10 "https://github.com/Openwrt-Passwall/openwrt-passwall/releases/latest" | grep -o 'tag/[^/]*$' | cut -d/ -f2)
  fi
  echo "$t"
}

dl() {
  local tag="$1" name="$2" out="$3"
  local url="https://github.com/Openwrt-Passwall/openwrt-passwall/releases/download/$tag/$name"
  if [ -n "$MIRROR" ]; then
    curl -sL --connect-timeout 15 -o "$out" "$MIRROR$url" 2>>"$LOG"
  else
    if ! curl -sL --connect-timeout 15 -o "$out" "$url" 2>>"$LOG"; then
      log "-- 直连失败，尝试镜像 --"
      for m in "https://ghfast.top/" "https://ghproxy.net/" "https://gh-proxy.com/"; do
        curl -sL --connect-timeout 15 -o "$out" "$m$url" 2>>"$LOG" && break
      done
    fi
  fi
}

backup() {
  local dir=/etc/passwall_backup
  mkdir -p "$dir"
  local f="$dir/passwall.conf.$(date +%Y%m%d-%H%M%S)"
  cp /etc/config/passwall "$f" 2>/dev/null && log "配置已备份到 $f"
  ls -1t "$dir"/passwall.conf.* 2>/dev/null | tail -n +6 | while read -r f2; do rm -f "$f2"; done
}

backups() {
  for f in $(ls -1t /etc/passwall_backup/passwall.conf.* 2>/dev/null); do
    echo "$(basename "$f")|$(du -h "$f" | awk '{print $1}')"
  done
}

restore_backup() {
  local f="$1"
  case "$f" in */*|*..*) echo "非法文件名"; return 1 ;; esac
  local src="/etc/passwall_backup/$f"
  if [ ! -f "$src" ]; then echo "备份不存在：$f"; return 1; fi
  cp "$src" /etc/config/passwall
  /etc/init.d/passwall restart
  echo "已恢复备份 $f 并重启 Passwall"
}

delete_backup() {
  local f="$1"
  case "$f" in */*|*..*) echo "非法文件名"; return 1 ;; esac
  rm -f "/etc/passwall_backup/$f"
  echo "已删除备份 $f"
}

delete_all_backups() {
  local n=0
  for f in /etc/passwall_backup/passwall.conf.*; do
    [ -e "$f" ] || continue
    rm -f "$f" && n=$((n+1))
  done
  echo "已删除全部备份（共 $n 份）"
}

clear_history() {
  : > /etc/passwall_upgrade_history
  echo "升级历史已清空"
}

do_upgrade() {
  local target="$1" tag tagmain cur old new
  touch "$MARK"
  trap 'rm -f "$MARK"' EXIT
  : > "$LOG"
  log "==== $(date) 开始升级 Passwall ===="

  if [ -z "$target" ]; then
    tag=$(get_latest_tag)
    [ -z "$tag" ] && { log "获取最新版本失败，请检查网络"; exit 1; }
    log "最新版本: $tag"
    tagmain=${tag%%-*}
    cur=$(opkg info luci-app-passwall 2>/dev/null | grep -m1 '^Version' | awk '{print $2}' | cut -d- -f1)
    if [ "$tagmain" = "$cur" ]; then
      log "已是最新版本 $tagmain，无需升级"
      exit 0
    fi
  else
    tag="$target"
    case "$tag" in *-*) ;; *) tag="$target-1" ;; esac
    tagmain=${tag%%-*}
    log "安装指定版本: $tag"
  fi

  backup

  log "-- 下载 luci-app-passwall_${tagmain}_all.ipk --"
  dl "$tag" "22.03-_luci-app-passwall_${tagmain}_all.ipk" /tmp/luci-app-passwall.ipk
  log "-- 下载 luci-i18n-passwall-zh-cn_${tagmain}_all.ipk --"
  dl "$tag" "22.03-_luci-i18n-passwall-zh-cn_${tagmain}_all.ipk" /tmp/luci-i18n-passwall-zh-cn.ipk

  if [ ! -s /tmp/luci-app-passwall.ipk ]; then
    log "下载失败（文件为空），可能该版本不存在，已中止安装"
    exit 1
  fi
  if grep -a -q 'Not Found\|404: Not Found\|<html' /tmp/luci-app-passwall.ipk 2>/dev/null; then
    log "下载到的是错误页面（可能该版本不存在），已中止安装"
    exit 1
  fi

  old=$(opkg info luci-app-passwall 2>/dev/null | grep -m1 '^Version' | awk '{print $2}')
  opkg install --force-reinstall /tmp/luci-app-passwall.ipk /tmp/luci-i18n-passwall-zh-cn.ipk >> "$LOG" 2>&1
  /etc/init.d/passwall restart >> "$LOG" 2>&1
  new=$(opkg info luci-app-passwall 2>/dev/null | grep -m1 '^Version' | awk '{print $2}')
  echo "$(date '+%F %T') | $old -> $new | 目标: $tag" >> "$HIST"
  log "==== 升级结束，当前版本: $new ===="
}

components() {
  for pkg in luci-app-passwall luci-i18n-passwall-zh-cn xray-core sing-box v2ray-geodata chinadns-ng hysteria naiveproxy tuic-client trojan-plus shadowsocks-rust v2ray-plugin; do
    if opkg status "$pkg" 2>/dev/null | grep -q '^Status: install'; then
      echo "$pkg|$(opkg info "$pkg" 2>/dev/null | grep -m1 '^Version' | awk '{print $2}')"
    fi
  done
}

case "${1:-upgrade}" in
  upgrade)     do_upgrade "$2" ;;
  components)  components ;;
  backups)     backups ;;
  restore)     restore_backup "$2" ;;
  delete)      delete_backup "$2" ;;
  clear)       delete_all_backups ;;
  clearhist)   clear_history ;;
  *)           do_upgrade ;;
esac
SCR
chmod +x /usr/bin/passwall_upgrade.sh
echo "[OK] 主脚本已创建"

touch /etc/passwall_upgrade_history
echo "[OK] 历史记录文件已创建"

# 2. LuCI 页面（服务 -> Passwall 升级）
mkdir -p /usr/lib/lua/luci/controller
cat > /usr/lib/lua/luci/controller/passwall_up.lua << 'LUA'
module("luci.controller.passwall_up", package.seeall)

function index()
	entry({"admin", "services", "passwall_up"}, call("index_action"), _("Passwall 升级"), 99).dependent = false
end

function index_action()
	local http = require "luci.http"
	local util = require "luci.util"
	local function run(cmd) return util.exec(cmd) or "" end
	local msg = ""

	if http.formvalue("do") == "upgrade" then
		run("test -f /tmp/passwall_upgrade_running || (touch /tmp/passwall_upgrade_running; nohup /usr/bin/passwall_upgrade.sh upgrade >/dev/null 2>&1 &)")
	elseif http.formvalue("do") == "upgrade_ver" then
		local ver = http.formvalue("version") or ""
		if ver:match("^[%d%.%-]+$") then
			run("test -f /tmp/passwall_upgrade_running || (touch /tmp/passwall_upgrade_running; nohup /usr/bin/passwall_upgrade.sh upgrade '" .. ver .. "' >/dev/null 2>&1 &)")
		end
	elseif http.formvalue("do") == "restart" then
		run("/etc/init.d/passwall restart >/tmp/pw_svc.log 2>&1")
	elseif http.formvalue("do") == "stop" then
		run("/etc/init.d/passwall stop >/tmp/pw_svc.log 2>&1")
	elseif http.formvalue("do") == "start" then
		run("/etc/init.d/passwall start >/tmp/pw_svc.log 2>&1")
	elseif http.formvalue("do") == "mirror" then
		local m = http.formvalue("mirror") or ""
		if m == "" or m:find("^https://") == 1 then
			run("echo 'MIRROR=" .. m .. "' > /etc/passwall_upgrade.conf")
		end
	elseif http.formvalue("do") == "cron" then
		if http.formvalue("cron") == "on" then
			run("grep -q 'passwall_upgrade.sh' /etc/crontabs/root 2>/dev/null || echo '0 4 * * * /usr/bin/passwall_upgrade.sh upgrade' >> /etc/crontabs/root")
		else
			run("sed -i '/passwall_upgrade.sh/d' /etc/crontabs/root")
		end
	elseif http.formvalue("do") == "restore" then
		local f = http.formvalue("file") or ""
		if f:match("^[%w%.%-]+$") then
			msg = run("/usr/bin/passwall_upgrade.sh restore '" .. f .. "' 2>&1")
		end
	elseif http.formvalue("do") == "delete" then
		local f = http.formvalue("file") or ""
		if f:match("^[%w%.%-]+$") then
			msg = run("/usr/bin/passwall_upgrade.sh delete '" .. f .. "' 2>&1")
		end
	elseif http.formvalue("do") == "clear" then
		msg = run("/usr/bin/passwall_upgrade.sh clear 2>&1")
	elseif http.formvalue("do") == "clearhist" then
		msg = run("/usr/bin/passwall_upgrade.sh clearhist 2>&1")
	end

	local running = run("test -f /tmp/passwall_upgrade_running && echo 1 || echo 0"):gsub("%s+$", "")
	local ver = run("opkg info luci-app-passwall 2>/dev/null | grep -m1 '^Version' | awk '{print $2}'")
	local comps = run("/usr/bin/passwall_upgrade.sh components 2>/dev/null")
	local hist = run("tail -n 10 /etc/passwall_upgrade_history 2>/dev/null")
	local logtail = run("tail -n 60 /tmp/passwall_upgrade.log 2>/dev/null")
	local mirror = run(". /etc/passwall_upgrade.conf 2>/dev/null; echo \"$MIRROR\""):gsub("%s+$", "")
	local cronon = run("grep -q 'passwall_upgrade.sh' /etc/crontabs/root 2>/dev/null && echo 1 || echo 0"):gsub("%s+$", "")
	local bks = run("/usr/bin/passwall_upgrade.sh backups 2>/dev/null")
	local brow = ""
	for line in bks:gmatch("[^\n]+") do
		local bn, bs = line:match("([^|]+)|([^|]*)")
		brow = brow .. "<tr><td>" .. bn .. "</td><td>" .. (bs or "") .. "</td>"
		brow = brow .. "<td><form method='post' style='display:inline'><input type='hidden' name='do' value='restore'><input type='hidden' name='file' value='" .. bn .. "'><button type='submit'>恢复</button></form>"
		brow = brow .. "<form method='post' style='display:inline'><input type='hidden' name='do' value='delete'><input type='hidden' name='file' value='" .. bn .. "'><button type='submit' style='color:#c00'>删除</button></form></td></tr>"
	end

	local rows = ""
	for line in comps:gmatch("[^\n]+") do
		local pkg, pver = line:match("([^|]+)|([^|]*)")
		rows = rows .. "<tr><td>" .. pkg .. "</td><td>" .. (pver or "") .. "</td></tr>"
	end

	local refresh = ""
	if running == "1" then
		local uri = http.getenv("REQUEST_URI") or ""
		if uri ~= "" then
			local sep = uri:find("?") and "&" or "?"
			refresh = "<meta http-equiv='refresh' content='3;url=" .. uri .. sep .. "t=" .. os.time() .. "'>"
		else
			refresh = "<meta http-equiv='refresh' content='3'>"
		end
	end

	local function sel(v, o)
		if v == o then return " selected" else return "" end
	end

	http.header("Content-Type", "text/html; charset=utf-8")
	http.header("Cache-Control", "no-store, no-cache, must-revalidate")
	http.header("Pragma", "no-cache")
	http.write_header()
	http.write("<html><head><meta charset='utf-8'>" .. refresh .. "<title>Passwall 升级</title>")
	http.write("<style>body{font-family:sans-serif;max-width:900px;margin:0 auto;padding:16px}button,input,select{font-size:15px;padding:8px 14px;margin:2px}table{border-collapse:collapse;width:100%}td,th{border:1px solid #ddd;padding:6px 10px;text-align:left}pre{background:#f5f5f5;padding:10px;overflow:auto;white-space:pre-wrap}</style></head><body>")
	http.write("<h2>Passwall 升级工具</h2>")
	if msg ~= "" then
		http.write("<p style='background:#e8f5e9;padding:8px'>" .. msg .. "</p>")
	end
	http.write("<h3>当前版本：<b>" .. ver .. "</b></h3>")

	http.write("<h4>升级</h4>")
	if running == "1" then
		http.write("<p style='color:orange'>正在升级中，本页每 3 秒自动刷新…</p>")
	else
		http.write("<form method='post' style='display:inline'><input type='hidden' name='do' value='upgrade'><button type='submit'>立即升级到最新版</button></form>")
		http.write("<form method='post' style='display:inline'><input type='hidden' name='do' value='upgrade_ver'><input type='text' name='version' placeholder='如 26.7.1' pattern='[0-9.\\-]+'><button type='submit'>安装指定版本</button></form>")
	end

	http.write("<h4>镜像源</h4>")
	http.write("<form method='post'><input type='hidden' name='do' value='mirror'><select name='mirror'>")
	http.write("<option value=''" .. sel(mirror, "") .. ">直连（下载失败会自动切换镜像）</option>")
	http.write("<option value='https://ghfast.top/'" .. sel(mirror, "https://ghfast.top/") .. ">ghfast.top</option>")
	http.write("<option value='https://ghproxy.net/'" .. sel(mirror, "https://ghproxy.net/") .. ">ghproxy.net</option>")
	http.write("<option value='https://gh-proxy.com/'" .. sel(mirror, "https://gh-proxy.com/") .. ">gh-proxy.com</option>")
	http.write("</select><button type='submit'>保存镜像</button></form>")

	http.write("<h4>自动升级</h4>")
	http.write("<form method='post'><input type='hidden' name='do' value='cron'><input type='hidden' name='cron' value='" .. (cronon == "1" and "off" or "on") .. "'><button type='submit'>" .. (cronon == "1" and "关闭自动升级（当前：每天凌晨 4 点）" or "开启自动升级（每天凌晨 4 点）") .. "</button></form>")

	http.write("<h4>服务控制</h4>")
	http.write("<form method='post' style='display:inline'><input type='hidden' name='do' value='restart'><button type='submit'>重启 Passwall</button></form>")
	http.write("<form method='post' style='display:inline'><input type='hidden' name='do' value='start'><button type='submit'>启动</button></form>")
	http.write("<form method='post' style='display:inline'><input type='hidden' name='do' value='stop'><button type='submit'>停止</button></form>")

	http.write("<h4>配置备份</h4>")
	if brow == "" then
		http.write("<p>暂无备份。升级前会自动备份配置到 /etc/passwall_backup/</p>")
	else
		http.write("<table><tr><th>备份文件</th><th>大小</th><th>操作</th></tr>" .. brow .. "</table>")
	end
	http.write("<form method='post'><input type='hidden' name='do' value='clear'><button type='submit' style='color:#c00' onclick='return confirm(\"确定删除全部备份？此操作不可恢复\")'>全部删除备份</button></form>")

	http.write("<h4>核心组件版本</h4>")
	http.write("<table><tr><th>组件</th><th>版本</th></tr>" .. rows .. "</table>")

	http.write("<h4>升级历史</h4>")
	http.write("<pre>" .. hist .. "</pre>")
	http.write("<form method='post'><input type='hidden' name='do' value='clearhist'><button type='submit' style='color:#c00' onclick='return confirm(\"确定清空升级历史？\")'>清空升级历史</button></form>")

	http.write("<h4>升级日志</h4>")
	http.write("<pre>" .. logtail .. "</pre>")

	http.write("</body></html>")
end
LUA
echo "[OK] LuCI 页面已创建"

# 3. 刷新 LuCI
/etc/init.d/uhttpd restart 2>/dev/null
echo "[完成] 打开 LuCI：服务 -> Passwall 升级"
