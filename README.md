# Tsubasa Manager

轻量化 Tsubasa 一键安装与管理脚本，适用于 Debian 12 / 13。

基于官方 Tsubasa 核心，支持 IPv4 / IPv6 双栈入口、自动获取最新正式版、Yamabiko 客户端配置导出、核心更新及卸载检查。

## 功能特点

- 自动识别 AMD64 / ARM64 架构
- 自动安装所需依赖
- 自动获取官方 Latest Release
- SHA256 完整性校验
- 自动生成 256 bit 随机密码
- 支持 IPv4 / IPv6 入口交互选择
- 自动处理 IPv6 地址方括号
- 支持手动指定公网 IP
- 支持 NAT 内外端口不同
- 自定义服务端 UDP 端口
- 自定义客户端 SOCKS5 端口
- 自动配置 systemd 开机自启
- 一键导出 Yamabiko TOML 配置
- 更新核心时保留原有配置及密码
- 更新失败尝试自动回滚
- 卸载后检查网络状态
- 无需 Docker，无需域名，无需证书

## 系统要求

| 项目 | 要求 |
|---|---|
| 系统 | Debian 12 / 13 |
| 架构 | AMD64 / ARM64 |
| 权限 | root |
| 服务管理 | systemd |
| 网络 | 支持 UDP |
| 虚拟网卡 | TUN/TAP |
| Python | 3.11+ |

推荐使用 KVM 虚拟机。

LXC、OpenVZ 等环境需确认已开放 TUN/TAP 及相应网络管理权限。

## 一键安装

```bash
curl -fsSL -o tsubasa-manager.sh https://raw.githubusercontent.com/WhiteMitty/tsubasa-manager/main/tsubasa-manager.sh && bash tsubasa-manager.sh
```

如果系统尚未安装 curl，请先执行：

```bash
apt update && apt install -y curl ca-certificates
```

## 管理菜单

```text
Tsubasa Manager   ·   Debian 12 / 13

  1  安装官方最新正式版
  2  导出 Yamabiko TOML
  3  更新到官方 latest
  4  查看状态
  5  卸载
  0  退出
```

后续重新进入管理菜单：

```bash
bash tsubasa-manager.sh
```

## 快捷命令

### 安装

```bash
bash tsubasa-manager.sh install
```

### 导出客户端配置

```bash
bash tsubasa-manager.sh export
```

支持重新选择 IPv4 / IPv6 入口及本地 SOCKS5 端口。

不会重置密码，不会重启服务。

### 更新核心

```bash
bash tsubasa-manager.sh update
```

每次更新均重新查询官方最新正式版。

下载和校验完成后再停止原服务，更新失败时尝试恢复旧版本。

### 查看状态

```bash
bash tsubasa-manager.sh status
```

### 卸载

```bash
bash tsubasa-manager.sh uninstall
```

根据提示输入大写 `DELETE` 确认卸载。

## 默认配置

| 参数 | 默认值 |
|---|---|
| 服务端监听端口 | 15300/UDP |
| 客户端 SOCKS5 | 127.0.0.1:10880 |
| 服务端隧道地址 | 10.9.0.1/24 |
| 客户端隧道地址 | 10.9.0.2/24 |
| Gateway | 开启 |
| Streams | 开启 |
| FEC | 开启 |
| Multi | 开启 |
| Obfs | 开启 |
| Firewall 自动管理 | 关闭 |

请自行确认 VPS 防火墙及云平台安全组已放行对应 UDP 端口。

脚本不清空现有 nftables 规则，不额外写入持久化 sysctl 调优配置。

## 双栈入口

安装时自动探测 VPS 的公网 IPv4 / IPv6 地址。

```text
4) IPv4   203.0.113.10
6) IPv6   [2001:db8::10]

选择入口 4 / 6 / m 手动填写：
```

- 输入 `4` 使用 IPv4
- 输入 `6` 使用 IPv6
- 输入 `m` 手动指定 IP 地址

公网地址通过 ipify 探测，请与 VPS 管理面板核对。

支持自动处理 IPv6 地址格式。

IPv4 示例：

```toml
exits = ["VPS=203.0.113.10:15300"]
```

IPv6 示例：

```toml
exits = ["VPS=[2001:db8::10]:15300"]
```

入口地址的选择仅决定客户端如何连接 VPS，不强制目标网站的出口地址族。

## NAT VPS

支持服务端监听端口与公网映射端口不同。

例如：

| 项目 | 端口 |
|---|---|
| VPS 内部监听 | 15300 |
| 公网映射端口 | 35000 |
| 客户端连接端口 | 35000 |

需提前在服务商控制面板配置 UDP 端口映射。

## Windows 客户端

下载官方 Yamabiko：

https://github.com/AFK-in-RL/yamabiko/releases/latest

选择对应 Windows 架构的压缩包并解压。

将脚本输出的客户端配置复制到任意 `.toml` 文件中。

例如：

```text
JP-01.toml
US-01.toml
HK-01.toml
```

配置示例：

```toml
password = "YOUR_PASSWORD"
exits = ["VPS=203.0.113.10:15300"]
mode = "proxy"
socks-listen = "127.0.0.1:10880"
tun-addr = "10.9.0.2/24"

[route]
domestic = "none"

[fec]
enabled = true

[obfs]
enabled = true
```

在客户端目录打开 PowerShell：

```powershell
.\yamabiko.exe -config .\JP-01.toml
```

保持窗口运行。

另开一个 PowerShell 测试出口：

```powershell
curl.exe --proxy socks5h://127.0.0.1:10880 https://api64.ipify.org
```

## 接入 v2rayN

添加一个 SOCKS 节点。

| 参数 | 值 |
|---|---|
| 类型 | SOCKS5 |
| 地址 | 127.0.0.1 |
| 端口 | 10880 |
| 用户名 | 留空 |
| 密码 | 留空 |

如果安装时修改了本地端口，请同步修改。

建议先独立测试 Yamabiko，再接入其他代理客户端。

## 多设备使用

多个客户端同时连接同一服务端时，请分别使用不同的隧道地址。

| 设备 | tun-addr |
|---|---|
| Server | 10.9.0.1/24 |
| Client 1 | 10.9.0.2/24 |
| Client 2 | 10.9.0.3/24 |
| Client 3 | 10.9.0.4/24 |

脚本默认导出 `10.9.0.2/24`，其他设备请自行修改。

## 服务管理

| 功能 | 命令 |
|---|---|
| 启动 | `systemctl start tsubasa` |
| 停止 | `systemctl stop tsubasa` |
| 重启 | `systemctl restart tsubasa` |
| 状态 | `systemctl status tsubasa` |
| 开机自启 | `systemctl enable tsubasa` |
| 取消自启 | `systemctl disable tsubasa` |
| 实时日志 | `journalctl -u tsubasa -f` |
| 最近日志 | `journalctl -u tsubasa -n 100 --no-pager` |

## 安装路径

| 文件 | 用途 |
|---|---|
| `/opt/tsubasa-manager/tsubasa-tun` | 核心程序 |
| `/opt/tsubasa-manager/exit.toml` | 服务端配置 |
| `/opt/tsubasa-manager/password.env` | 密码文件 |
| `/opt/tsubasa-manager/manager.json` | 安装记录 |
| `/etc/systemd/system/tsubasa.service` | systemd 服务 |

## 卸载说明

卸载时执行以下操作：

- 停止服务并确认进程退出
- 取消开机自启
- 删除 systemd 服务文件
- 删除核心程序
- 删除服务端配置
- 删除密码及安装记录
- 清理空安装目录
- 检查 UDP 端口占用
- 检查隧道地址及路由
- 对比安装前后的 IPv4 Forwarding 状态
- 对比安装前后的 nftables 规则摘要
- 可选择删除下载的管理脚本

出于对现有系统及其他服务的保护，脚本不会强制清空防火墙、重置系统转发参数或删除系统共享依赖。

发现网络状态差异时会给出警告，请根据实际情况检查。

本脚本仅负责管理自身安装的实例，不接管其他脚本或手动安装的服务。

## 注意事项

- 请妥善保管客户端 TOML，其中包含连接密码。
- 请勿将实际使用的配置文件上传至公开仓库。
- 本地 SOCKS5 模式仅处理交给代理的应用流量。
- 请确保 10.9.0.0/24 未与现有网络发生冲突。
- 下载采用官方 SHA256 清单进行完整性校验，未额外验证作者签名。
- 上游版本及配置格式可能发生变化，更新前建议阅读官方发布说明。
- 建议首次部署使用独立测试环境。

## 上游项目

- [Tsubasa](https://github.com/AFK-in-RL/tsubasa)
- [Tsubasa Releases](https://github.com/AFK-in-RL/tsubasa/releases/latest)
- [Yamabiko](https://github.com/AFK-in-RL/yamabiko)
- [Yamabiko Releases](https://github.com/AFK-in-RL/yamabiko/releases/latest)

## 声明

本项目为独立的第三方安装管理工具，与上游项目无隶属关系。

不内置、不修改、不重新分发上游核心程序，安装时直接从上游官方 GitHub Releases 获取。

请遵守上游项目的许可证及非商业使用条款。