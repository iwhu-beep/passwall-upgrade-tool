# Passwall 升级工具 (passwall-upgrade-tool)

OpenWrt / iStoreOS 下 Passwall 的一键升级与管理工具。页面完全嵌入 LuCI 框架（带主题样式和侧边栏），不需要记命令，在图形界面点按钮即可完成升级。

## 功能

- **一键升级到最新版**：自动从 GitHub Releases 获取最新版本并安装
- **安装指定版本**：输入版本号（如 `26.7.1`）即可安装对应历史版本
- **升级前自动备份配置**：升级前自动备份 `/etc/config/passwall` 到 `/etc/passwall_backup/`，自动保留最近 5 份
- **配置备份管理**：页面列出全部备份，可一键**恢复**或**删除**
- **核心组件版本一览**：页面表格列出已安装的 xray、sing-box、chinadns-ng 等组件及版本
- **升级历史记录**：记录每次升级的时间、新旧版本号
- **镜像源切换**：GitHub 直连下载失败时自动切换镜像（ghfast / ghproxy），也可手动指定
- **一键服务控制**：页面上直接重启 / 启动 / 停止 Passwall
- **自动升级开关**：一个按钮开启/关闭"每天凌晨 4 点自动升级"

## 安装

1. 打开 LuCI → **系统 → TTYD 终端**（或 SSH 登录路由器）
2. 打开 `passwall_upgrade_setup.run`（或 `.sh`），**全选复制全部内容**
3. 粘贴到 TTYD 终端，回车执行，看到 `[完成]` 即安装成功
4. 刷新 LuCI 页面（Ctrl+F5）→ **服务 → Passwall 升级** 即可使用

或者把 `.run` 文件上传到路由器后执行：

```sh
sh /tmp/passwall_upgrade_setup.run
```

## 使用

打开 LuCI → **服务 → Passwall 升级**：

- 点 **立即升级到最新版**：自动检测并升级到 GitHub 上最新版
- 在输入框填版本号点 **安装指定版本**：安装指定历史版本
- **配置备份** 区域：对每次升级前生成的备份可一键恢复 / 删除
- **自动升级** 按钮：开启后每天凌晨 4 点自动检查并升级
- 升级时页面每 3 秒自动刷新显示进度，后台执行，关闭页面不影响

## 配置备份与恢复

- 升级前会自动备份配置到 `/etc/passwall_backup/passwall.conf.<日期时间>`（保留最近 5 份）
- 页面的 **配置备份** 区域可以直接 **恢复**（覆盖当前配置并重启 Passwall）或 **删除** 指定备份
- 命令行恢复：`cp /etc/passwall_backup/passwall.conf.XXXX /etc/config/passwall` 然后重启 Passwall

## 原理

升级脚本从 [Openwrt-Passwall/openwrt-passwall](https://github.com/Openwrt-Passwall/openwrt-passwall) 的 GitHub Releases 下载 `22.03-_luci-app-passwall_<版本号>_all.ipk` 及中文语言包，用 `opkg install --force-reinstall` 安装，不依赖 SourceForge 软件源（部分网络无法访问 SourceForge）。

## 说明

- 适用于 opkg 包管理器（OpenWrt 24.10 及更早）。25.12+ 的 apk 系统暂不支持
- 脚本会自动按你的网络情况选择直连或镜像下载
