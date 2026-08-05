#!/bin/sh
# Passwall 升级工具增强版 - 一键安装脚本（LuCI 框架内嵌版）
# 用法：打开 LuCI 的 TTYD 终端（或 SSH），把本文件全部内容复制粘贴进去回车执行一次即可
# 功能：升级到最新版 / 安装指定版本 / 镜像源切换 / 自动升级开关 / 服务控制 / 组件版本一览 / 升级历史 / 配置备份管理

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

versions() {
  curl -s -A "Mozilla/5.0" --connect-timeout 10 "https://api.github.com/repos/Openwrt-Passwall/openwrt-passwall/tags?per_page=100" | grep -o '"name":"[^"]*"' | cut -d'"' -f4
}

do_upgrade() {
  local target="$1" tag tagmain cur old new tries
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
  tries=0
  while ! opkg install --force-reinstall /tmp/luci-app-passwall.ipk /tmp/luci-i18n-passwall-zh-cn.ipk >> "$LOG" 2>&1; do
    tries=$((tries+1))
    if [ "$tries" -ge 5 ]; then
      log "-- opkg 安装失败（锁被占用），已中止 --"
      exit 1
    fi
    log "-- opkg 锁被占用，等待 10 秒重试($tries/5) --"
    sleep 10
  done
  /etc/init.d/passwall restart >> "$LOG" 2>&1
  new=$(opkg info luci-app-passwall 2>/dev/null | grep -m1 '^Version' | awk '{print $2}')
  echo "$(date '+%F %T') | $old -> $new | 目标: $tag" >> "$HIST"
  log "==== 升级结束，当前版本: $new ===="
}

case "${1:-upgrade}" in
  upgrade)     do_upgrade "$2" ;;
  backups)     backups ;;
  restore)     restore_backup "$2" ;;
  delete)      delete_backup "$2" ;;
  clear)       delete_all_backups ;;
  clearhist)   clear_history ;;
  versions)    versions ;;
  *)           do_upgrade ;;
esac
SCR
chmod +x /usr/bin/passwall_upgrade.sh
echo "[OK] 主脚本已创建"

touch /etc/passwall_upgrade_history
echo "[OK] 历史记录文件已创建"

# 2. LuCI 控制器（服务 -> Passwall 升级）
mkdir -p /usr/lib/lua/luci/controller
cat > /usr/lib/lua/luci/controller/passwall_up.lua << 'LUA'
module("luci.controller.passwall_up", package.seeall)

function index()
	entry({"admin", "services", "passwall_up"}, call("index_action"), _("Passwall 升级"), 99).dependent = false
end

function index_action()
	local http = require "luci.http"
	local util = require "luci.util"
	local tpl = require "luci.template"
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
		msg = "已重启 Passwall"
	elseif http.formvalue("do") == "stop" then
		run("/etc/init.d/passwall stop >/tmp/pw_svc.log 2>&1")
		msg = "已停止 Passwall"
	elseif http.formvalue("do") == "start" then
		run("/etc/init.d/passwall start >/tmp/pw_svc.log 2>&1")
		msg = "已启动 Passwall"
	elseif http.formvalue("do") == "mirror" then
		local m = http.formvalue("mirror") or ""
		if m == "" or m:find("^https://") == 1 then
			run("echo 'MIRROR=" .. m .. "' > /etc/passwall_upgrade.conf")
			msg = "镜像源已切换"
		end
	elseif http.formvalue("do") == "cron" then
		if http.formvalue("cron") == "on" then
			run("grep -q 'passwall_upgrade.sh' /etc/crontabs/root 2>/dev/null || echo '0 4 * * * /usr/bin/passwall_upgrade.sh upgrade' >> /etc/crontabs/root")
			msg = "自动升级已开启（每天凌晨 4 点）"
		else
			run("sed -i '/passwall_upgrade.sh/d' /etc/crontabs/root")
			msg = "自动升级已关闭"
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

	local data = {}
	data.running = run("test -f /tmp/passwall_upgrade_running && echo 1 || echo 0"):gsub("%s+$", "")
	data.ver = run("opkg info luci-app-passwall 2>/dev/null | grep -m1 '^Version' | awk '{print $2}'"):gsub("%s+$", "")
	data.vers = {}
	for line in run("/usr/bin/passwall_upgrade.sh versions 2>/dev/null"):gmatch("[^\n]+") do
		data.vers[#data.vers + 1] = line
	end
	data.hist = run("tail -n 10 /etc/passwall_upgrade_history 2>/dev/null")
	data.logtail = run("tail -n 60 /tmp/passwall_upgrade.log 2>/dev/null")
	data.mirror = run(". /etc/passwall_upgrade.conf 2>/dev/null; echo \"$MIRROR\""):gsub("%s+$", "")
	data.cronon = run("grep -q 'passwall_upgrade.sh' /etc/crontabs/root 2>/dev/null && echo 1 || echo 0"):gsub("%s+$", "")
	data.bks = {}
	for line in run("/usr/bin/passwall_upgrade.sh backups 2>/dev/null"):gmatch("[^\n]+") do
		local bn, bs = line:match("([^|]+)|([^|]*)")
		data.bks[#data.bks + 1] = { name = bn, size = bs }
	end
	data.msg = msg

	tpl.render("passwall_up/index", { data = data })
end
LUA
echo "[OK] LuCI 控制器已创建"

# 3. LuCI 视图（页面在框架内显示，带主题样式）
mkdir -p /usr/lib/lua/luci/view/passwall_up
cat > /usr/lib/lua/luci/view/passwall_up/index.htm << 'VIEW'
<%+header%>
<script type="text/javascript">
//<![CDATA[
<% if data.running == "1" then %>
window.setTimeout(function() {
	var u = location.pathname + "?t=" + Date.now();
	location.href = u;
}, 3000);
<% end %>
//]]>
</script>
<style type="text/css">
.pw-card { margin-bottom: 14px; }
.pw-ver { font-size: 18px; font-weight: bold; }
.pw-msg { margin-bottom: 12px; }
.pw-row { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
.pw-row form { display: inline; margin: 0; }
.pw-hint { color: #888; font-size: 12px; }
.pw-pre { max-height: 300px; overflow: auto; white-space: pre-wrap; background: #f7f7f7; padding: 10px; border: 1px solid #ddd; border-radius: 3px; }
</style>

<h2><%:Passwall 升级工具%></h2>

<% if data.msg and data.msg ~= "" then %>
<div class="alert-message notice"><%= data.msg %></div>
<% end %>

<fieldset class="cbi-section pw-card">
	<legend><%:状态与升级%></legend>
	<div class="cbi-section-node">
		<div class="cbi-row">
			<div class="cbi-value">
				<label class="cbi-value-title"><%:当前版本%></label>
				<div class="cbi-value-field">
					<span class="pw-ver"><%= data.ver %></span>
					<% if data.running == "1" then %>
					<span class="label label-warning"><%:正在升级中，页面每 3 秒自动刷新…%></span>
					<% end %>
				</div>
			</div>
		</div>
		<div class="cbi-row">
			<div class="cbi-value">
				<label class="cbi-value-title"><%:升级操作%></label>
				<div class="cbi-value-field">
					<% if data.running ~= "1" then %>
					<div class="pw-row">
						<form method="post" class="inline">
							<input type="hidden" name="do" value="upgrade" />
							<button type="submit" class="cbi-button cbi-button-apply"><%:立即升级到最新版%></button>
						</form>
						<form method="post" class="inline">
							<input type="hidden" name="do" value="upgrade_ver" />
							<select name="version" class="cbi-input-select" style="width:9em">
								<option value=""><%:选择版本…%></option>
								<% for _, v in ipairs(data.vers) do %>
								<option value="<%= v %>"><%= v %></option>
								<% end %>
							</select>
							<button type="submit" class="cbi-button cbi-button-apply"><%:安装指定版本%></button>
						</form>
					</div>
					<% end %>
				</div>
			</div>
		</div>
		<div class="cbi-row">
			<div class="cbi-value">
				<label class="cbi-value-title"><%:服务控制%></label>
				<div class="cbi-value-field">
					<div class="pw-row">
						<form method="post" class="inline"><input type="hidden" name="do" value="restart" /><button type="submit" class="cbi-button cbi-button-apply"><%:重启%></button></form>
						<form method="post" class="inline"><input type="hidden" name="do" value="start" /><button type="submit" class="cbi-button cbi-button-apply"><%:启动%></button></form>
						<form method="post" class="inline"><input type="hidden" name="do" value="stop" /><button type="submit" class="cbi-button cbi-button-reset"><%:停止%></button></form>
					</div>
				</div>
			</div>
		</div>
	</div>
</fieldset>

<fieldset class="cbi-section pw-card">
	<legend><%:设置%></legend>
	<div class="cbi-section-node">
		<div class="cbi-row">
			<div class="cbi-value">
				<label class="cbi-value-title"><%:下载镜像%></label>
				<div class="cbi-value-field">
					<div class="pw-row">
						<form method="post" class="inline">
							<input type="hidden" name="do" value="mirror" />
							<select name="mirror" class="cbi-input-select">
								<option value="" <% if data.mirror == "" then %>selected<% end %>><%:直连（失败自动切换镜像）%></option>
								<option value="https://ghfast.top/" <% if data.mirror == "https://ghfast.top/" then %>selected<% end %>>ghfast.top</option>
								<option value="https://ghproxy.net/" <% if data.mirror == "https://ghproxy.net/" then %>selected<% end %>>ghproxy.net</option>
								<option value="https://gh-proxy.com/" <% if data.mirror == "https://gh-proxy.com/" then %>selected<% end %>>gh-proxy.com</option>
							</select>
							<button type="submit" class="cbi-button cbi-button-apply"><%:保存镜像%></button>
						</form>
					</div>
				</div>
			</div>
		</div>
		<div class="cbi-row">
			<div class="cbi-value">
				<label class="cbi-value-title"><%:自动升级%></label>
				<div class="cbi-value-field">
					<div class="pw-row">
						<form method="post" class="inline">
							<input type="hidden" name="do" value="cron" />
							<input type="hidden" name="cron" value="<% if data.cronon == "1" then %>off<% else %>on<% end %>" />
							<button type="submit" class="cbi-button cbi-button-action">
								<% if data.cronon == "1" then %><%:关闭自动升级%><% else %><%:开启自动升级%><% end %>
							</button>
						</form>
						<span class="pw-hint"><% if data.cronon == "1" then %><%:每天凌晨 4 点自动检查更新%><% else %><%:每天凌晨 4 点自动检查更新%><% end %></span>
					</div>
				</div>
			</div>
		</div>
	</div>
</fieldset>

<fieldset class="cbi-section pw-card">
	<legend><%:配置备份%></legend>
	<div class="cbi-section-node">
		<% if #data.bks == 0 then %>
		<p><%:暂无备份。升级前会自动备份配置到 /etc/passwall_backup/%></p>
		<% else %>
		<table class="table" width="100%">
			<tr class="tr table-titles">
				<th class="th"><%:备份文件%></th><th class="th"><%:大小%></th><th class="th"><%:操作%></th>
			</tr>
			<% for _, b in ipairs(data.bks) do %>
			<tr class="tr">
				<td class="td"><%= b.name %></td>
				<td class="td"><%= b.size %></td>
				<td class="td">
					<form method="post" class="inline"><input type="hidden" name="do" value="restore" /><input type="hidden" name="file" value="<%= b.name %>" /><button type="submit" class="cbi-button cbi-button-apply"><%:恢复%></button></form>
					<form method="post" class="inline"><input type="hidden" name="do" value="delete" /><input type="hidden" name="file" value="<%= b.name %>" /><button type="submit" class="cbi-button cbi-button-reset"><%:删除%></button></form>
				</td>
			</tr>
			<% end %>
		</table>
		<% end %>
		<div class="pw-row">
			<form method="post"><input type="hidden" name="do" value="clear" /><button type="submit" class="cbi-button cbi-button-reset" onclick="return confirm('<%:确定删除全部备份？此操作不可恢复%>')"><%:全部删除备份%></button></form>
		</div>
	</div>
</fieldset>

<fieldset class="cbi-section pw-card">
	<legend><%:升级历史%></legend>
	<div class="cbi-section-node">
		<% if data.hist and data.hist ~= "" then %>
		<pre class="pw-pre"><%= data.hist %></pre>
		<% else %>
		<p><%:暂无升级记录%></p>
		<% end %>
		<div class="pw-row">
			<form method="post"><input type="hidden" name="do" value="clearhist" /><button type="submit" class="cbi-button cbi-button-reset" onclick="return confirm('<%:确定清空升级历史？%>')"><%:清空升级历史%></button></form>
		</div>
	</div>
</fieldset>

<fieldset class="cbi-section pw-card">
	<legend><%:升级日志%></legend>
	<div class="cbi-section-node">
		<pre class="pw-pre"><%= data.logtail %></pre>
	</div>
</fieldset>

<%+footer%>
VIEW
echo "[OK] LuCI 视图已创建"

# 4. 刷新 LuCI
/etc/init.d/uhttpd restart 2>/dev/null
echo "[完成] 打开 LuCI：服务 -> Passwall 升级"
