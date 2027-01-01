# Tsubasa Manager

在自己的 VPS 上搭建 [Tsubasa](https://github.com/AFK-in-RL/tsubasa)，在电脑上一键连接。本项目包含两部分。
<br>
为舒适使用，宜配合其他代理软件使用，例如 v2rayN。

| 组成 | 运行在 | 作用 |
| --- | --- | --- |
| **管理脚本** `tsubasa-manager.sh` | VPS，Debian 12 / 13 | 安装服务端、更新核心、导出连接信息。安装后输入 `ts` 打开菜单 |
| **Tsubasa Desk** 图形客户端 | Windows 10 / 11 | 粘贴链接即可连接，管理多个节点，自动下载和更新 Yamabiko |

![Tsubasa Desk 界面](desk-preview.png)

## 三步上手

1. **VPS 上安装服务端。** 以 root 执行下面的命令，普通 VPS 的提示一路回车即可。结束时会显示一条 `tsubasa://` 链接，复制整行。

   ```bash
   curl -fsSL -o tsubasa-manager.sh https://raw.githubusercontent.com/WhiteMitty/tsubasa-manager/main/tsubasa-manager.sh && bash tsubasa-manager.sh install
   ```

2. **放行端口。** 在云安全组和主机防火墙放行 `15300/UDP`，改过端口就放行改后的。

3. **电脑上连接。** 从 [Releases](https://github.com/WhiteMitty/tsubasa-manager/releases/latest) 下载 Tsubasa Desk，解压后打开，粘贴链接，启动节点。详见 [Windows 客户端](#windows-客户端--tsubasa-desk)。

Linux 和 macOS 用户请看[手动配置](#手动配置--linux--macos--命令行)。

**主要特性**

- **安装**　自动识别 AMD64 / ARM64，补齐依赖，验证上游正式版清单签名与核心包 SHA256，生成 256 位随机密码，配置 systemd 自启。
- **连接**　支持 IPv4 / IPv6 入口、NAT 端口映射和多设备，可导出 Desk 链接、Yamabiko TOML、Mihomo YAML 或节点片段。
- **维护**　更新核心时保留密码和配置，启动失败尝试回滚。卸载后检查端口、隧道路由及防火墙状态。

无需 Docker、域名或证书。

## 服务端安装

在 VPS 上以 **root** 登录，在自己的工作目录中任选一条执行。两条命令都会将脚本保存为 `tsubasa-manager.sh`，覆盖当前目录的同名文件，下载成功后开始安装。

**curl**

```bash
curl -fsSL -o tsubasa-manager.sh https://raw.githubusercontent.com/WhiteMitty/tsubasa-manager/main/tsubasa-manager.sh && bash tsubasa-manager.sh install
```

**wget**

```bash
wget -O tsubasa-manager.sh https://raw.githubusercontent.com/WhiteMitty/tsubasa-manager/main/tsubasa-manager.sh && bash tsubasa-manager.sh install
```

如果两个工具都没有，先安装一个即可。

```bash
apt-get update && apt-get install -y curl ca-certificates
```

请先把脚本保存到本地文件，再运行 `bash tsubasa-manager.sh install`。不支持 `curl … | bash` 或进程替换。上面的两条命令已包含保存步骤。

已有安装时，重复执行只刷新管理脚本和快捷命令。更新核心用 `ts update`。新装默认启用 systemd 加固，旧版可运行 `ts harden`，确认后重启生效。

### 服务端系统要求

| 项目 | 要求 |
| --- | --- |
| 系统 | Debian 12 / 13，AMD64 或 ARM64，使用 systemd |
| 权限 | root，可创建 TUN 设备，具备网络管理权限 |
| 网络 | 允许 UDP 入站，`10.9.0.0/24` 与现有路由不冲突 |
| 依赖 | Bash、Python 3.11+。安装时自动补齐缺失的 Python、curl、OpenSSL、CA 证书、iproute2 和 nftables |

**LXC / OpenVZ**　需开放 `/dev/net/tun` 并支持 systemd 的命名空间与控制组限制。若启动报 `226/NAMESPACE` 或 `219/CGROUP`，请联系宿主机管理员核对容器权限。脚本不会自动关闭加固。

### 安装提示已有 tsubasa.service

用新版脚本重新执行 `bash tsubasa-manager.sh install`。核对核心路径和状态，输入 `y` 或 `Y` 同意迁移，回车取消。脚本先下载并校验新核心，再停止旧服务、备份服务文件和自启链接。旧程序与配置保留，安装后请用新密码重新导入客户端。

多条启动命令、额外启动条件或启停钩子会阻止自动迁移和强制停服。请在 VPS 上用 `systemctl cat tsubasa` 核对定义，输出可能含密码。

只想停服可执行 `bash tsubasa-manager.sh force-stop`。停服会保留服务文件，无法单独解决路径冲突。

## 安装时怎么填

普通 VPS 可沿用默认端口。请在主机防火墙和云安全组放行对应的 **UDP** 流量。

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| 服务端监听端口 | `15300/UDP` | VPS 实际监听的端口 |
| 公网入口 | 优先 IPv4 | `1` IPv4，`2` IPv6，`3` 手填 IP。探测失败时直接手填 |
| 公网 UDP 端口 | 与监听端口相同 | NAT 主机填服务商映射的外部端口 |
| Yamabiko SOCKS5 | `127.0.0.1:10880` | 电脑上的本地代理端口，无需在 VPS 放行 |
| 设备编号 | `2` | 对应 `10.9.0.2/24`，同时在线的设备使用不同编号 |
| 节点名称 | `Tsubasa` | 支持中文和国旗，如 `🇯🇵 东京 01`。开头的国旗会成为 Desk 里的节点图标 |
| Mihomo 混合端口 | `127.0.0.1:7890` | 生成独立 YAML 时设置，不能与 SOCKS5 端口相同 |

**双栈入口**　脚本通过 ipify 探测出口 IP，请与 VPS 面板核对。手填时只输入 IP，脚本会处理 IPv6 方括号。入口地址族不决定访问网站时的出口地址族。

**NAT 示例**　若服务商将公网 `35000/UDP` 映射到 VPS 的 `15300/UDP`，监听端口填 `15300`，公网端口填 `35000`。映射需事先在服务商面板配置。

使用 Desk 时，入口会自动写进链接，无需理会下表。

| 场景 | 生成的 Yamabiko 配置 |
| --- | --- |
| IPv4 | `exits = ["VPS=203.0.113.10:15300"]` |
| IPv6 | `exits = ["VPS=[2001:db8::10]:15300"]` |
| NAT | `exits = ["VPS=203.0.113.10:35000"]` |

## Windows 客户端 · Tsubasa Desk

Desk 是本项目的图形客户端，预览版。它负责导入链接、启动官方程序 [Yamabiko](https://github.com/AFK-in-RL/yamabiko)，并在本机提供 SOCKS5 代理，不用手写配置文件。

```text
浏览器等应用 → Mihomo 或 v2rayN（可选）→ Desk 启动的 Yamabiko → VPS 上的 Tsubasa
                                          本机 SOCKS5           公网 UDP
```

**系统要求**　64 位 Windows 10 / 11，.NET Framework 4.8（较新的系统已自带）。无需管理员权限，也无需安装。

### 1. 下载并打开

1. 打开 [Releases](https://github.com/WhiteMitty/tsubasa-manager/releases/latest)，在 **Assets** 中下载 `TsubasaDesk-版本号-windows.zip`。
2. 解压到一个固定的文件夹，例如 `D:\TsubasaDesk`。请先解压，不要在压缩包里直接运行。
3. 打开 `TsubasaDesk.exe`。程序没有代码签名，Windows 可能提示「已保护你的电脑」。确认文件来自本仓库后，点「更多信息」→「仍要运行」。

### 2. 准备 Yamabiko

点左下角的蓝色下载按钮。Desk 会获取官方最新版，验证官方签名和 SHA256 后，放进程序旁的 `yamabiko` 文件夹。

如果提示无法连接 GitHub，任选一种办法。

- 先打开其他代理软件的「系统代理」，再点一次下载。
- 用浏览器下载 [Yamabiko 最新正式版](https://github.com/AFK-in-RL/yamabiko/releases/latest) 中文件名含 `windows-amd64` 的压缩包，解压后点左下角的文件夹按钮，选择 `yamabiko.exe`。不要选 `yamabiko_gui.exe`。

### 3. 导入链接并启动

1. 复制安装结束时显示的 `tsubasa://` 整行。忘记保存时，在 VPS 运行 `ts link` 重新导出。
2. 在 Desk 点「导入链接」，或按 **Ctrl + I**，粘贴后导入。多个节点每行一条，可以一次导入。
3. 点「启动节点」。画面变绿并显示「运行中」后，看右侧的延迟。**出现毫秒数，说明已经连通公网。**

> **链接含连接密码。** 请勿公开、截图，也不要粘贴到在线转换网站。

### 4. 让应用走代理

Desk 只提供本机代理，**不会修改 Windows 的系统代理**。节点运行后会出现复制按钮，按用途选择。

| 你在用 | 点哪里 | 然后 |
| --- | --- | --- |
| 支持 SOCKS5 的应用或浏览器扩展 | 地址旁的复制图标 | 填入 `127.0.0.1` 和显示的端口，用户名、密码留空 |
| v2rayN 等客户端 | 复制 SOCKS5 | 从剪贴板导入，不支持时手动添加 SOCKS5 节点。名称为 `Tsubasa-节点名` |
| Mihomo | 复制 Mihomo | 追加到配置的 `proxies:` 列表，再把 `Tsubasa-节点名` 加入策略组并选中 |

**使用 Mihomo 时请关闭 TUN**，避免与隧道互相接管。在 PowerShell 可以验证出口，应返回 VPS 的出口 IP。端口以 Desk 显示的为准。

```powershell
curl.exe --max-time 15 --proxy socks5h://127.0.0.1:10880 https://api64.ipify.org
```

### 日常使用

- **启动与停止**　列表右侧的圆形按钮控制单个节点，可同时运行多个，每个节点使用不同的本地端口。右键节点有更多操作。
- **修改设置**　先停止节点，修改后按 **Ctrl + S**。改过本地端口或名称后，需要重新复制到其他应用。
- **关闭窗口**　会停止所有节点，关闭前会询问。Desk 不会开机自启，重启电脑后需重新打开。
- **更新 Yamabiko**　左下角显示当前版本。有新版时按钮变蓝，点击即可更新，优先通过正在运行的节点下载。更新不会打断连接，完成后会询问是否重启节点。
- **更新 Desk**　关闭程序，从 Releases 下载新版，覆盖原来的文件。节点保存在系统账户目录，不受影响。

### 多台电脑

每台电脑要用不同的设备编号。在 VPS 运行 `ts link`，选择 **2 添加设备**，把新链接导入另一台电脑。两台电脑共用同一条链接时会互相挤下线。

### Desk 常见问题

| 现象 | 处理 |
| --- | --- |
| 显示「运行中」，延迟为「测试失败」 | 运行中只代表本机代理已启动。请检查云安全组和防火墙的 UDP 放行、NAT 映射，以及 VPS 上的 `ts status` |
| 节点「异常停止」 | 原因显示在窗口底部。请按提示核对服务器地址、端口和 Yamabiko 版本 |
| 服务器 Ping 显示「无响应」 | 通常是服务器禁止了 Ping，不影响使用。启动节点后看延迟 |
| 提示本地端口被占用 | 停止节点，把「本地 SOCKS5 端口」换成其他数字，例如 `10890` |
| 执行 `ts rotate-key` 后连不上 | 旧链接已失效。在 VPS 重新运行 `ts link`，在 Desk 删除旧节点，再导入新链接 |
| 提示「临时模式」 | 当前 Windows 账户无法加密保存，退出后节点不会保留 |

<details>
<summary>数据、隐私与移除</summary>

- 节点信息用当前 Windows 账户加密，保存在 `%LOCALAPPDATA%\TsubasaDesk\nodes.bin`，换账户或换电脑后无法读取，请重新导入链接。
- 节点运行时，每分钟经代理访问一次 `http://www.gstatic.com/generate_204` 测量延迟。每次打开程序，会经节点查询一次 Yamabiko 的最新版本。未启动的节点只 Ping 服务器。
- Desk 不内置 Yamabiko，只从官方仓库下载，验签失败会丢弃。
- 不再使用时，关闭程序，删除解压的文件夹和 `%LOCALAPPDATA%\TsubasaDesk`。
- 源码随压缩包提供，位于 `src` 文件夹。在 Windows 上用 PowerShell 运行 `.\src\build.ps1` 可自行编译。

</details>

## 手动配置 · Linux / macOS / 命令行

使用 Desk 的 Windows 用户可以跳过本节。

### 1. 保存客户端配置

首次安装或执行 `ts export` 时，终端依次显示 **① Desk 导入链接、② Yamabiko TOML、③ Mihomo YAML**。手动配置使用第 ②、③ 段。只复制各段虚线之间的正文，保留缩进。已有分流规则时可用 `ts node 10880 "东京 01"` 单独生成节点片段。

| 输出 | 从哪里开始 | 复制到哪里 | 保存方式 |
| --- | --- | --- | --- |
| Yamabiko | `# 节点` 或 `password =` | `[obfs]` 下的 `enabled = true` | 保存为 `yamabiko.toml` |
| Mihomo 独立配置 | `mixed-port:` | `rules:` 下的 `MATCH` 规则行 | 另存为 `mihomo.yaml` |
| Mihomo 节点 | `- name:` | `udp: false` | 追加到已有 YAML 的 `proxies:` 列表 |

> **请妥善保管 TOML。** 其中含服务端密码，请勿上传至公开仓库。Windows 记事本另存时选择「所有文件」和 UTF-8，避免文件名末尾多出 `.txt`。

### 2. 下载并启动 Yamabiko

打开 [Yamabiko 最新正式版](https://github.com/AFK-in-RL/yamabiko/releases/latest)，在 **Assets** 中按客户端的操作系统和处理器架构选择安装包。下文使用命令行版，将 `yamabiko.toml` 放在解压后的可执行文件旁。

**以 Windows 为例**，在 `yamabiko.exe` 所在目录打开 PowerShell。

```powershell
.\yamabiko.exe -config .\yamabiko.toml
```

保持窗口运行，另开一个 PowerShell 测试出口。应返回 VPS 的出口 IP。

```powershell
curl.exe --max-time 15 --proxy socks5h://127.0.0.1:10880 https://api64.ipify.org
```

<details>
<summary>Linux / macOS 命令行示例</summary>

在发布页选择对应架构的命令行包，Linux 文件名含 `linux`，macOS 文件名含 `darwin`。在 `yamabiko` 所在目录启动客户端。

```bash
./yamabiko -config ./yamabiko.toml
```

保持进程运行，在另一个终端测试出口。

```bash
curl --max-time 15 --proxy socks5h://127.0.0.1:10880 https://api64.ipify.org
```

</details>

### 3. 接入 Mihomo 或 v2rayN

> **请关闭 Mihomo TUN。** 独立 YAML 用于系统代理或应用代理，不配置 DNS 劫持，也不转发 UDP。需要 QUIC、语音或全局 TUN 时，请另行配置并验证。

**Mihomo** 通过本机 SOCKS5 连接 Yamabiko。两者需在同一台设备上运行，单独导入 YAML 无法连接 Tsubasa。

- **新配置**　导入并启用 `mihomo.yaml`，开启系统代理，或将应用的 HTTP 代理设为 `127.0.0.1:7890`。独立配置将进入 Mihomo 的 TCP 流量交给 Yamabiko。
- **已有分流**　运行 `ts node 10880`，将输出追加到原有 `proxies:` 列表下，再将节点名（默认 `Tsubasa`）加入所用策略组并选中。不要重复添加顶层 `proxies:`。

```yaml
  - name: "Tsubasa"
    type: socks5
    server: 127.0.0.1
    port: 10880
    udp: false
```

**v2rayN** 添加 SOCKS5 节点，地址填 `127.0.0.1`，端口填 `10880`，用户名和密码留空。无需运行 Mihomo。

修改过本机端口时，请同步替换上面的端口。节点的 `udp: false` 不影响 Yamabiko 与 VPS 之间的 UDP 隧道。

## 管理菜单与快捷命令

安装后以 root 执行 `ts`。普通用户可运行 `ts --help`、`ts mihomo` 和 `ts node`。若已有同名命令，脚本会保留它，请改用 `/opt/tsubasa-manager/tsubasa-manager.sh`。

| 菜单 | 命令 | 用途 |
| --- | --- | --- |
| 1 | `bash tsubasa-manager.sh install` | 首次安装，或从新下载的脚本刷新管理工具 |
| 2 | `ts export` | 一次显示链接、TOML 和 YAML，重定向时仅输出 TOML |
| 3 | `ts update` | 下载并校验正式版后再切换核心 |
| 4 | `ts status` | 查看版本、端口、服务状态并检查监听 |
| 5 | `ts uninstall` | 全量卸载并检查残留 |
| 6 → 1 | `ts mihomo 10880` | 生成独立 YAML |
| 6 → 2 | `ts node 10880` | 只生成 SOCKS5 节点片段 |
| 7 | `ts link` | 导出 Tsubasa Desk 链接，包含连接密码、本地端口和设备编号 |
| 8 | `ts force-stop` | 停止服务，30 秒后仍未停止则强制终止，保留配置和自启设置 |
| — | `ts harden` | 确认后预检核心配置和新版服务定义，通过后迁移并重启 |
| — | `ts rotate-key` | 轮换共享密码，确认后重启，所有旧链接和 TOML 失效 |

`ts mihomo` 和 `ts node` 可在端口后指定名称，例如 `ts mihomo 10880 "🇯🇵 东京 01"`。

**重新导出**　`ts export` 可沿用首次安装时的参数，也可选择重新填写。停服时也能导出。后续导出保留初始参数，并登记用过的设备编号。

**添加设备**　运行 `ts link`（Desk）或 `ts export`（手动配置），选择 **2 添加设备**，沿用安装时的公网入口，输入未占用的编号（2–254）。例如第一台用 `2`，第二台用 `3`。旧版没有入口记录时按提示重新填写。旧版未记录的其他设备需自行核对。导出不会修改密码或重启服务。

**共享密码**　设备编号仅用于区分隧道地址。请只向可信设备分发链接或 TOML，所有设备共用一个密码，无法按编号撤销权限。若链接或 TOML 泄露，运行 `ts rotate-key` 并输入 `ROTATE`，然后为所有可信设备重新导出并导入。

<details>
<summary>服务管理、默认设置和安装路径</summary>

| 操作 | 命令 |
| --- | --- |
| 启动 / 停止 | `systemctl start tsubasa` / `systemctl stop tsubasa` |
| 重启 | `systemctl restart tsubasa` |
| 开机自启 / 取消 | `systemctl enable tsubasa` / `systemctl disable tsubasa` |
| 实时日志 | `journalctl -u tsubasa -f` |
| 最近日志 | `journalctl -u tsubasa -n 50 --no-pager` |

服务端隧道地址为 `10.9.0.1/24`，启用 Gateway、Streams、FEC 和 Multi，客户端配置启用 FEC 和 Obfs。

| 路径 | 用途 |
| --- | --- |
| `/usr/local/bin/ts` | 快捷命令 |
| `/opt/tsubasa-manager/tsubasa-manager.sh` | 管理脚本 |
| `/opt/tsubasa-manager/tsubasa-tun` | 服务端核心 |
| `/opt/tsubasa-manager/exit.toml` | 服务端配置 |
| `/opt/tsubasa-manager/password.env` | 密码文件 |
| `/opt/tsubasa-manager/manager.json` | 安装记录与初始入口 |
| `/etc/systemd/system/tsubasa.service` | systemd 服务 |

</details>

## 网络与更新

- 迁移时若强制终止旧服务，或发现已有网关规则，`ts status` 会提示复核。卸载时即使规则数量未变，也会提示仍存在的旧网关表、NAT 规则及 IPv4 转发状态。
- `firewall = false` 关闭上游主机防火墙管理及相关限速功能。启用 `gateway` 后，核心仍可能开启 IPv4 转发并添加 NAT、转发规则。异常退出后请核对残留。
- `ts update` 验证签名和哈希，再用新核心执行 `-check`。拒绝降级与跨协议代际自动更新。预检失败时原服务保持运行，终端会显示精简的错误原因。
- 自行修改服务文件后仍可查看状态、导出配置。更新、迁移和卸载前需先核对并恢复托管的服务定义。

## 卸载

```bash
ts uninstall
```

**只确认一次。** 输入 `y` 或 `Y` 回车执行全量卸载。其他输入或直接回车均取消。

脚本停止服务，移除自启链接、服务文件、托管的 `ts` 命令、管理脚本、安装记录、密码、核心、配置和可识别的临时文件。**手动改过的核心与配置也会删除，请提前备份。** 核验通过的下载副本会在确认前列出并一并删除。

卸载后检查 UDP 端口、隧道地址、路由、IPv4 转发和 nftables 规则摘要。若可读取 iptables，还会对比本隧道带 `tsubasa-gw` 标记的 NAT 规则数量。仅全局规则摘要或转发参数变化时会提醒复核，不判定为卸载失败。保留共享依赖、历史日志和额外文件，不强制清空防火墙或重置系统转发参数。自行添加的云安全组规则和端口映射请另行撤销。

卸载服务端不会影响电脑。移除 Desk 见[数据、隐私与移除](#desk-常见问题)。

管理命令通过 `/run/tsubasa-manager.lock` 互斥。这个空文件仅 root 可读写，命令退出即释放锁，文件保留至重启。

## 上游项目

[Tsubasa](https://github.com/AFK-in-RL/tsubasa) · [Tsubasa Releases](https://github.com/AFK-in-RL/tsubasa/releases/latest) · [Yamabiko](https://github.com/AFK-in-RL/yamabiko) · [Mihomo SOCKS 配置](https://wiki.metacubex.one/config/proxies/socks/)

本项目为独立的第三方工具，与上游作者无隶属关系，脚本和 Desk 均不内置或重新分发上游程序。两者都用[上游固定公钥](https://github.com/AFK-in-RL/tsubasa/blob/main/internal/update/update.go)验证官方 SHA256 清单的 Ed25519 签名，缺失或验证失败会停止安装或更新。校验范围不含管理脚本和 Desk 本身。请遵守上游许可及非商业使用条款。

 [MIT](LICENSE)
