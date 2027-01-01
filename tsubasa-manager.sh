#!/usr/bin/env bash
# WhiteMitty/tsubasa-manager - Debian 12/13, Bash + Python standard library.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C.UTF-8
run_manager() {
    local source_file="${BASH_SOURCE[0]:-}"
    case "${1:-menu}" in
        help|-h|--help)
            cat <<'HELP'
Tsubasa Manager  v0.2.1    输入 ts 打开菜单

  首次安装    bash tsubasa-manager.sh install
  刷新脚本    bash tsubasa-manager.sh setup

  ts status       查看版本、入口和监听状态
  ts export       显示链接、TOML 和 YAML，重定向时仅输出 TOML
  ts link         仅显示 Desk 导入链接（含密码）
  ts mihomo       独立 YAML     示例  ts mihomo 10880 "东京 01"
  ts node         节点片段      示例  ts node 10880 "东京 01"

  ts update       更新核心
  ts harden       更新服务权限设置
  ts rotate-key   更换共享密码，旧配置随即失效
  ts force-stop   停止服务，超时后强制终止
  ts uninstall    全量卸载，确认后删除密码和配置
HELP
            return ;;
        mihomo|node) ;;
        *)
            if (( EUID != 0 )); then echo '请用 root 运行。' >&2; return 1; fi
            if [[ ! -d /run/systemd/system ]]; then echo '需要正在运行的 systemd。' >&2; return 1; fi
            ;;
    esac
    case "${1:-menu}" in
        install|setup|menu|'')
            if [[ ! -f "$source_file" || ! -r "$source_file" ]] ||
               ! awk '{ sub(/[[:space:]]+$/, ""); if (length) last=$0 }
                      END { exit (last != "run_manager \"$@\"") }' < "$source_file"; then
                echo '请先完整下载脚本到文件，再用 bash tsubasa-manager.sh install 运行。' >&2
                return 1
            fi ;;
    esac
    if ! command -v python3 >/dev/null; then
        case "${1:-menu}" in
            menu|install|force-stop|'')
                apt-get update >&2
                DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3 >&2 ;;
            *) echo '请先安装 python3。' >&2; return 1 ;;
        esac
    fi
    python3 -I -c 'import sys; sys.exit(sys.version_info < (3,11))' || {
        echo '需要 Python 3.11 或更新版本。' >&2
        return 1
    }
    umask 077
    exec python3 -I - "$source_file" "$@" <<'PYTHON'
import base64
from contextlib import contextmanager
import fcntl
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import platform
import re
import secrets
import shutil
import signal
import stat
import subprocess as sp
import sys
import tarfile
import tempfile
import time
import tomllib
from urllib.parse import quote, urlencode

LOCK_FILE = Path('/run/tsubasa-manager.lock')
ROOT = Path('/opt/tsubasa-manager')
SERVICE = 'tsubasa.service'
UNIT = Path('/etc/systemd/system') / SERVICE
CORE = ROOT / 'tsubasa-tun'
STATE = ROOT / 'manager.json'
CONF = ROOT / 'exit.toml'
ENV = ROOT / 'password.env'
OLD = [Path('/etc/tsubasa'), Path('/usr/local/bin/tsubasa-tun')]
RELEASES = 'https://github.com/AFK-in-RL/tsubasa/releases'
YAMABIKO_LATEST = 'https://github.com/AFK-in-RL/yamabiko/releases/latest'
NETWORK = ipaddress.ip_network('10.9.0.0/24')
MARK = 'WhiteMitty/tsubasa-manager:1'
SCRIPT = Path(sys.argv[1]).absolute()
MANAGER = ROOT / 'tsubasa-manager.sh'
SHORT = Path('/usr/local/bin/ts')
ENABLED = UNIT.parent / 'multi-user.target.wants' / SERVICE
LEGACY_UNIT = f"""# {MARK}
[Unit]
Description=Tsubasa gateway (tsubasa-manager)
Wants=network-online.target
After=network-online.target nftables.service

[Service]
Type=simple
WorkingDirectory={ROOT}
EnvironmentFile={ENV}
ExecStart={CORE} -config {CONF}
Restart=on-failure
RestartSec=5
TimeoutStopSec=30
UMask=0077
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
"""

HARDENING = """AmbientCapabilities=CAP_NET_ADMIN CAP_NET_RAW CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_RAW CAP_NET_BIND_SERVICE CAP_CHOWN
DeviceAllow=/dev/net/tun rw
NoNewPrivileges=yes
ProtectHome=yes
ProtectControlGroups=yes
RestrictNamespaces=yes
LockPersonality=yes
"""
UNIT_TEXT = LEGACY_UNIT.replace('[Service]\n', '[Service]\n' + HARDENING)
AUTHOR = '7tXwC482GPdghpxmsA3+QikhSb1YNlTJG3cONZZF/pc='

def info(msg):
    print(msg, file=sys.stderr, flush=True)

def accent(text, color='36'):
    if sys.stderr.isatty() and 'NO_COLOR' not in os.environ and os.getenv('TERM') != 'dumb':
        return f'\033[1;{color}m{text}\033[0m'
    return text

def heading(title):
    info('\n' + accent('▸ ' + title))

def choose(prompt, options, default=None):
    while True:
        value = ask(prompt).lower() or default
        if value and value in options:
            return value
        info('请输入以下编号  ' + ' / '.join(options))

def require(ok, msg):
    if not ok:
        raise RuntimeError(msg)

def ask(prompt):
    try:
        tty = open('/dev/tty', 'r', encoding='utf-8', errors='replace')
    except OSError:
        raise RuntimeError('需要交互终端，请登录 VPS 后运行，或使用 ssh -t。') from None
    with tty:
        print(prompt, end='', file=sys.stderr, flush=True)
        text = tty.readline()
    if not text:
        raise EOFError('终端已关闭')
    return text.strip()

def cmd(*args, check=True, quiet=False):
    p = sp.run([str(a) for a in args], stdout=sp.PIPE, text=True,
               stderr=sp.DEVNULL if quiet else None, errors='replace')
    if check and p.returncode:
        raise RuntimeError(f'命令失败 ({p.returncode})：{" ".join(map(str,args))}')
    return p

def out(*args):
    return cmd(*args).stdout.strip()

def ctl(*args, **kwargs):
    return cmd('systemctl', *args, **kwargs)

def active():
    return ctl('is-active', '--quiet', SERVICE, check=False).returncode == 0

def digest(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()

def save(path, text, mode=0o600, exclusive=False):
    # Write on the same filesystem before atomic replacement.
    prefix = '.ts-write-' if path.parent == ROOT else None
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=prefix, delete=False) as f:
        temp = Path(f.name)
        try:
            f.write(text.encode())
            f.flush()
            os.fchmod(f.fileno(), mode)
            os.fsync(f.fileno())
            if exclusive:
                os.link(temp, path)
            else:
                os.replace(temp, path)
        finally:
            temp.unlink(missing_ok=True)

def points_to(link, target):
    return link.is_symlink() and os.path.abspath(link.parent / link.readlink()) == str(target)

def managed_script(state):
    return (MANAGER.is_file() and not MANAGER.is_symlink()
            and state.get('manager_sha256') == digest(MANAGER))

def owned_shortcut(state):
    return state.get('shortcut') is True and (points_to(SHORT, MANAGER) or
            (not SHORT.is_symlink() and SHORT.is_file() and digest(SHORT) == state.get('manager_sha256')))

def entry():
    if MANAGER.is_file() and SHORT.is_file() and (points_to(SHORT, MANAGER) or
            (not SHORT.is_symlink() and digest(SHORT) == digest(MANAGER))):
        return 'ts'
    return str(MANAGER)

def read_source():
    require(SCRIPT.is_file(), '请先将脚本下载到文件后运行。')
    source = SCRIPT.read_text(encoding='utf-8')
    require(source.startswith('#!/usr/bin/env bash') and source.rstrip().splitlines()[-1] == 'run_manager "$@"',
            '管理脚本内容不完整。')
    return source

def setup(state, source=None):
    require(not (points_to(SHORT, MANAGER) and not state.get('shortcut')),
            f'已有未托管的链接 {SHORT} 指向管理脚本，请先核对。')
    require(not os.path.lexists(MANAGER) or managed_script(state),
            f'{MANAGER} 已被修改或不属于本工具，未覆盖。')
    source = source if source is not None else read_source()
    old_link = points_to(SHORT, MANAGER)
    owned = owned_shortcut(state)
    old_public = SHORT.read_text(encoding='utf-8') if owned and not old_link else None
    previous = MANAGER.read_text(encoding="utf-8") if MANAGER.exists() else None
    published = False
    save(MANAGER, source, 0o700)
    try:
        search = '/usr/local/sbin:/usr/local/bin:' + os.environ['PATH']
        if not owned and (os.path.lexists(SHORT) or shutil.which('ts', path=search)):
            info('已有同名 ts，保留原命令。')
        else:
            if not SHORT.parent.exists():
                SHORT.parent.mkdir(mode=0o755)
                SHORT.parent.chmod(0o755)
            # Public code contains no runtime secrets. Keep /opt data private.
            save(SHORT, source, 0o755, exclusive=not owned)
            published = owned = True
        updated = dict(state, manager_sha256=digest(MANAGER), shortcut=owned)
        if 'unit_sha256' not in state and known_unit(state):
            updated['unit_sha256'] = digest(UNIT)
        if SCRIPT.name == MANAGER.name and SCRIPT.resolve() != MANAGER and not SCRIPT.is_symlink():
            updated['download_path'] = str(SCRIPT.resolve())
        save(STATE, json.dumps(updated))
        state.update(updated)
    except BaseException:
        if published:
            if old_public is not None:
                save(SHORT, old_public, 0o755)
            else:
                SHORT.unlink(missing_ok=True)
                if old_link:
                    SHORT.symlink_to(MANAGER)
        if previous is None:
            MANAGER.unlink(missing_ok=True)
        else:
            save(MANAGER, previous, 0o700)
        raise
    info(f'管理入口  {entry()}  ·  查看状态  {entry()} status')

def valid_port(val):
    return bool(re.fullmatch('[1-9][0-9]{0,4}', val)) and int(val) <= 65535

def port(prompt, default):
    while True:
        val = ask(f'{prompt} [{default}]：') or str(default)
        if valid_port(val):
            return int(val)
        info('请输入 1 到 65535 的整数。')

def address(s):
    s = s.strip()
    if s.startswith('[') and s.endswith(']'):
        s = s[1:-1]
    ip = ipaddress.ip_address(s)
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    if '%' in s or str(ip) == '255.255.255.255' or ip.is_loopback or ip.is_link_local or ip.is_multicast or ip.is_unspecified:
        raise ValueError('不可用的入口地址')
    return str(ip) if ip.version == 4 else f'[{ip}]'

def installation_endpoint(state):
    values = state.get('endpoint')
    if values is None:
        return None
    require(isinstance(values, list) and len(values) == 4 and isinstance(values[0], str)
            and all(type(i) is int and 1 <= i <= 65535 for i in values[1:])
            and 2 <= values[3] <= 254, '安装时的入口记录无效，请核对 manager.json。')
    return (address(values[0]), *values[1:])

def devices(state):
    values = state.get('devices', [])
    require(isinstance(values, list) and all(type(n) is int and 2 <= n <= 254 for n in values),
            '设备编号记录异常。')
    first = installation_endpoint(state)
    return set(values) | ({first[3]} if first else set())

def select_endpoint(listen, saved=None, used=()):
    if saved:
        host, external, local, device = saved
        heading('安装时的客户端参数')
        info(f'  入口 {host}:{external}  ·  SOCKS5 {local}  ·  隧道 10.9.0.{device}')
        choice = choose('1 沿用  /  2 添加设备  /  3 重新填写 [1]：', ('1','2','3'), '1')
        if choice == '1':
            return saved
        if choice == '2':
            local = port('新设备 SOCKS5 端口', local)
            return host, external, local, device_number(set(used) | {device})

    heading('公网入口  ·  正在通过 ipify 探测 IPv4 / IPv6')
    options = {}
    for code, family, site in [('1','4','api'), ('2','6','api6')]:
        p = cmd('curl','-q','-'+family,'-fsS','--max-time','5','--noproxy','*',
                f'https://{site}.ipify.org', check=False, quiet=True)
        try:
            if not p.returncode and str(ipaddress.ip_address(p.stdout.strip()).version) == family:
                options[code] = address(p.stdout)
        except ValueError:
            pass
    info('请与 VPS 面板核对，出口 IP 不符时选 3。' if options else '未探测到公网 IP，请手动输入。')
    if options:
        for code, label in [('1','IPv4'),('2','IPv6')]:
            info(f"  {code}  {label}    {options.get(code, '未检测到')}")
        info('  3  手动输入 IP')
    default = next(iter(options), '3')
    choice = choose(f'公网入口 [{default}]：', [*options, '3'], default) if options else '3'
    if choice == '3':
        while True:
            try:
                host = address(ask('IPv4 或 IPv6（不含端口）：'))
                break
            except ValueError:
                info('请输入有效的入口 IP。')
    else:
        host = options[choice]
    external = port('公网 UDP 端口（NAT 填映射端口）', listen)
    local = port('Yamabiko 本地 SOCKS5 端口', 10880)
    if used:
        info('已登记编号  ' + device_list(used) + '  ·  仅为原设备补发时可复用')
    return host, external, local, device_number()

def device_list(numbers):
    spans = []
    for n in sorted(numbers):
        if spans and n == spans[-1][1] + 1:
            spans[-1][1] = n
        else:
            spans.append([n, n])
    return ', '.join(str(a) if a == b else f'{a}–{b}' for a,b in spans)

def device_number(exclude=()):
    require(len(exclude) < 253, '设备编号已全部登记，请选择重新填写以复用已有编号。')
    default = str(next(n for n in range(2,255) if n not in exclude))
    if exclude:
        info('已登记编号  ' + device_list(exclude))
    while True:
        device = ask(f'隧道设备编号 2–254，同时在线请勿重复 [{default}]：') or default
        if re.fullmatch('[1-9][0-9]{0,2}', device) and 2 <= int(device) <= 254 and int(device) not in exclude:
            return int(device)
        info('请输入 2 到 254 之间未使用的编号。')

def render(key, endpoint):
    host, external, local, device = endpoint
    require(re.fullmatch('[a-f0-9]{64}',key), '密码格式异常，未输出。')
    return f'''password = "{key}"
exits = ["VPS={host}:{external}"]
mode = "proxy"
socks-listen = "127.0.0.1:{local}"
tun-addr = "10.9.0.{device}/24"

[fec]
enabled = true

[obfs]
enabled = true'''

def valid_name(name):
    return (isinstance(name,str) and 1 <= len(name) <= 48 and name == name.strip()
            and name.isprintable() and ',' not in name
            and name.upper() not in {'DIRECT','REJECT','REJECT-DROP','PASS','COMPATIBLE','GLOBAL'})

def node_name(default='Tsubasa'):
    if not valid_name(default):
        default = 'Tsubasa'
    while True:
        name = ask(f'节点名称 [{default}]：') or default
        if valid_name(name):
            return name
        info('请用 1–48 个可见字符，避开英文逗号和 DIRECT、REJECT 等保留名称。')

def share_link(key, endpoint, name='Tsubasa'):
    host, external, local, device = endpoint
    require(re.fullmatch('[a-f0-9]{64}',key), '密码格式异常，未输出。')
    require(0 < len(name) <= 48 and name.isprintable(), '名称须为 1–48 个可见字符。')
    query = urlencode({'obfs':'tls', 'ip':f'10.9.0.{device}/24', 'local':local, 'fec':1})
    return f'tsubasa://{key}@{host}:{external}?{query}#{quote(name, safe="")}'

def show_link(link):
    emit_config('Tsubasa Desk  ·  复制整行导入，含密码请勿公开', link)

def mihomo(local, mixed=None, name='Tsubasa'):
    require(valid_name(name), '节点名无效，请检查长度、英文逗号和保留名称。')
    label = json.dumps(name,ensure_ascii=False)
    rule = json.dumps('MATCH,'+name,ensure_ascii=False)
    node = f"""  - name: {label}
    type: socks5
    server: 127.0.0.1
    port: {local}
    udp: false"""
    if mixed is None:
        return node
    require(local != mixed, 'Mihomo 和 Yamabiko 不能共用端口。')
    return f"""mixed-port: {mixed}
allow-lan: false
bind-address: 127.0.0.1
mode: rule

proxies:
{node}

rules:
  - {rule}"""

def emit_config(title, text):
    if sys.stdout.isatty():
        info('\n' + accent('=' * 52))
        info(accent('  ' + title))
        info('-' * 52)
    print(text, flush=True)
    if sys.stdout.isatty():
        info('-' * 52)

def mixed_port(local, default=None, interactive=True):
    if type(default) is not int or not 1 <= default <= 65535 or default == local:
        default = 7890 if local != 7890 else 7891
    if not interactive:
        return default
    while True:
        value = port('Mihomo 混合端口', default)
        if value != local:
            return value
        info('混合端口不能与 SOCKS5 端口相同。')

def show_yaml(local, snippet=False, interactive=True, name='Tsubasa'):
    if interactive:
        name = node_name()
    if snippet:
        emit_config('Mihomo 节点  ·  追加至 proxies 列表，保留缩进', mihomo(local,name=name))
        info(f'将「{name}」加入正在使用的策略组。')
        return
    mixed = mixed_port(local,interactive=interactive)
    emit_config('mihomo.yaml  ·  独立配置', mihomo(local,mixed,name))
    info(f'先启动同机 Yamabiko（SOCKS5 {local}），再加载 YAML。')
    info(f'应用代理 127.0.0.1:{mixed}  ·  请关闭 Mihomo TUN，仅代理 TCP。')

def password():
    m = re.fullmatch(r'TSUBASA_PASSWORD=([a-f0-9]{64})', ENV.read_text().strip())
    require(m, '密码文件格式异常。')
    return m[1]

def output_options(endpoint, state, link_only=False):
    names = state.get('node_names', {})
    saved = names.get(str(endpoint[3])) if isinstance(names,dict) else None
    default = saved if valid_name(saved) else 'Tsubasa'
    if not link_only and not sys.stdout.isatty():
        return default, None
    name = node_name(default)
    ports = state.get('mixed_ports', {})
    previous = ports.get(str(endpoint[3])) if isinstance(ports,dict) else None
    return name, None if link_only else mixed_port(endpoint[2], previous)

def show(endpoint, name='Tsubasa', mixed=None):
    key = password()
    toml = render(key,endpoint)
    if not sys.stdout.isatty():
        print(toml, flush=True)
        return
    link = share_link(key,endpoint,name)
    mixed = mixed_port(endpoint[2], mixed, interactive=False)
    yaml = mihomo(endpoint[2],mixed,name)
    heading(f'节点  {name}  ·  隧道 10.9.0.{endpoint[3]}  ·  SOCKS5 127.0.0.1:{endpoint[2]}')
    info(accent('链接和 TOML 含密码，请勿公开。','33'))
    info('Desk 复制第 1 段。手动配置复制第 2、3 段，保留缩进，跳过分隔线。')
    emit_config('1 / 3   Tsubasa Desk  ·  导入链接（复制整行）', link)
    emit_config('2 / 3   Yamabiko  ·  yamabiko.toml', f'# 节点：{name}\n{toml}')
    emit_config('3 / 3   Mihomo  ·  mihomo.yaml', yaml)
    info(accent('=' * 52))
    heading('手动连接  ·  先启动 Yamabiko，再加载 YAML')
    info(f'客户端下载  {YAMABIKO_LATEST}')
    info(r'Windows        .\yamabiko.exe -config .\yamabiko.toml')
    info('Linux / macOS  ./yamabiko -config ./yamabiko.toml')
    info(f'Mihomo  127.0.0.1:{mixed}  ·  请关闭 TUN，仅代理 TCP。')

def fetch(url, *options):
    return out('curl','-q','-fsSL','--proto','=https','--proto-redir','=https',
               '--max-redirs','8','--retry','3','--connect-timeout','12','--max-time','240',
               '-H','Cache-Control: no-cache',*options,url)

def latest():
    # Resolve once, then pin both artifacts to that exact release.
    url = fetch(RELEASES+'/latest','-o','/dev/null','-w','%{url_effective}')
    m = re.fullmatch(re.escape(RELEASES)+r'/tag/(v?[0-9]+(?:\.[0-9]+){1,3})/?', url)
    require(m,'无法验证官方正式版的目标标签，已停止。')
    return m[1]

def version(tag):
    require(isinstance(tag, str) and re.fullmatch(r'v?[0-9]+(?:\.[0-9]+){1,3}', tag),
            '无法识别版本号，取消自动更新。')
    parts = list(map(int,tag.removeprefix('v').split('.')))
    return tuple(parts + [0]*(4-len(parts)))

def verify_list(folder, url):
    # Verify the unmodified bytes, including the original final newline.
    manifest, signature, public = (folder/name for name in ('sums','signature','author.der'))
    fetch(url, '--max-filesize','65536','-o',manifest)
    fetch(url+'.sig','--max-filesize','1024','-o',signature)
    try:
        raw = base64.b64decode(signature.read_bytes().strip(), validate=True)
    except ValueError:
        raise RuntimeError('清单签名编码无效，已停止。') from None
    require(len(raw)==64, '官方清单签名格式异常。')
    signature.write_bytes(raw)
    # RFC 8410 SubjectPublicKeyInfo for an Ed25519 verification key.
    public.write_bytes(bytes.fromhex('302a300506032b6570032100') + base64.b64decode(AUTHOR,validate=True))
    result = cmd('openssl','pkeyutl','-verify','-pubin','-keyform','DER','-inkey',public,
                 '-rawin','-in',manifest,'-sigfile',signature,check=False,quiet=True)
    require(result.returncode == 0, '官方清单 Ed25519 验签失败，已停止。')
    return manifest.read_text(encoding='utf-8')

def check_detail(stderr, key):
    # Diagnostics can quote a custom config line. Never echo the supplied PSK.
    detail = next((line.strip() for line in reversed(stderr.splitlines()) if line.strip()), '')
    detail = ''.join(c for c in detail if c.isprintable()).replace(key, '[已隐藏]')
    detail = re.sub(r'(?i)\b[0-9a-f]{64}\b', '[已隐藏]', detail)
    detail = re.sub(r'(?i)\b\w+://\S+', '[地址已隐藏]', detail)
    detail = re.sub(r'(?i)((?:password|passwd|secret|token|psk|private[-_ ]?key)["\x27]?\s*[:=]).*',
                    r'\1 [已隐藏]', detail)
    return detail[:300]

def preflight(binary, key):
    try:
        result = sp.run([str(binary),'-config',str(CONF),'-check'], cwd=ROOT,
                        env={'PATH':os.environ['PATH'],'TSUBASA_PASSWORD':key,'LC_ALL':'C.UTF-8'},
                        stdin=sp.DEVNULL, stdout=sp.DEVNULL, stderr=sp.PIPE,
                        text=True, encoding='utf-8', errors='replace', timeout=20)
    except sp.TimeoutExpired:
        raise RuntimeError('核心 -check 预检超过 20 秒，已停止。') from None
    if result.returncode:
        detail = check_detail(result.stderr, key) or '请核对 exit.toml 及核心版本。'
        raise RuntimeError(f'核心 -check 预检失败（退出码 {result.returncode}）：{detail}')

def download(folder, tag):
    arch = {'x86_64':'amd64','aarch64':'arm64','arm64':'arm64'}.get(platform.machine())
    require(arch,'只支持 amd64 或 arm64。')
    base = RELEASES + '/download/' + tag + '/'
    release = tag.removeprefix('v')
    sums = verify_list(folder, base+'SHA256SUMS-'+release)
    wanted = f'tsubasa-{release}-linux-{arch}.tar.gz'
    candidates = []
    for line in sums.splitlines():
        m = re.fullmatch(r'([0-9a-fA-F]{64})\s+\*?(?:\./)?([A-Za-z0-9._+-]+)',line.strip())
        if m and m[2] == wanted:
            candidates.append((m[1].lower(),m[2]))
    require(len(candidates)==1,'版本清单缺少唯一的对应架构安装包。')
    expected, name = candidates[0]
    info(f'下载 {name}，核对同版本 SHA256…')
    archive = folder / 'release.tar.gz'
    fetch(base+name,'--max-filesize','268435456','-o',archive)
    require(digest(archive)==expected,'安装包 SHA256 不匹配。')
    result = folder/'new'
    with tarfile.open(archive,'r:gz') as tar:
        files = [f for f in tar if f.isfile() and Path(f.name).name=='tsubasa-tun']
        require(len(files)==1 and 0<files[0].size<512*1024**2,'压缩包中的核心文件异常。')
        with tar.extractfile(files[0]) as src, result.open('xb') as dst:
            shutil.copyfileobj(src,dst)
    with result.open('rb') as f:
        hdr = f.read(20)
    require(hdr[:6]==b'\x7fELF\x02\x01' and int.from_bytes(hdr[18:20],'little')==
            {'amd64':62,'arm64':183}[arch], '核心 ELF 架构不匹配。')
    result.chmod(0o755)
    return result

def dependencies():
    missing = [pkg for pkg, names in [('curl',['curl']),('openssl',['openssl']),('iproute2',['ip','ss']),
                ('nftables',['nft'])] if not all(shutil.which(n) for n in names)]
    if not Path('/etc/ssl/certs/ca-certificates.crt').is_file():
        missing.append('ca-certificates')
    if missing:
        info('安装缺失依赖：'+' '.join(missing))
        for flags in [['update'],['install','-y','--no-install-recommends',*missing]]:
            sp.run(['apt-get',*flags],check=True,stdout=sys.stderr,
                   env=dict(os.environ,DEBIAN_FRONTEND='noninteractive'))

def check_network():
    require(Path('/dev/net/tun').is_char_device(),'缺少 /dev/net/tun，请开启 TUN/TAP。')
    for route in json.loads(out('ip','-j','-4','route','show','table','main')):
        dest = route.get('dst','default')
        if dest not in ('default','0.0.0.0/0'):
            require(not NETWORK.overlaps(ipaddress.ip_network(dest,strict=False)),
                    f'隧道网段与路由 {dest} 重叠，请先检查。')
    # Check ability to create a TUN interface before installing anything.
    with open('/dev/net/tun','r+b',buffering=0) as dev:
        import struct
        fcntl.ioctl(dev,0x400454ca,struct.pack('16sH22x',b'tsmtest%d',0x1001))

def gateway_rules():
    # Read the selected iptables backend only. Never flush or delete rules.
    if not shutil.which('iptables'):
        return None
    try:
        result = cmd('iptables','-t','nat','-S','POSTROUTING',check=False,quiet=True)
    except OSError:
        return None
    if result.returncode:
        return None
    return sum(1 for line in result.stdout.splitlines()
               if re.search(r'(?:^|\s)-s\s+' + re.escape(str(NETWORK)) + r'(?=\s|$)', line)
               and re.search(r'--comment\s+["\x27]?tsubasa-gw\b',line)
               and re.search(r'-j\s+MASQUERADE(?:\s|$)',line))

def snapshot():
    data = {'forward':Path('/proc/sys/net/ipv4/ip_forward').read_text().strip()}
    rules = out('nft','-s','list','ruleset')
    data['gateway_rules'] = gateway_rules()
    data['gateway_tables'] = re.findall(r'(?m)^\s*table\s+ip\s+(tsubasa_gw(?:_10_9_0_0_24)?)\s*\{',rules)
    data['gateway_table'] = 'tsubasa_gw_10_9_0_0_24' in data['gateway_tables']
    data['nft'] = hashlib.sha256(rules.encode()).hexdigest()
    return data

def gateway_tables(data):
    if 'gateway_tables' in data:
        return set(data['gateway_tables'])
    return {'tsubasa_gw_10_9_0_0_24'} if data.get('gateway_table') else set()

def needs_review(state):
    # Older manager.json files have counts but no migration flag.
    return bool(state.get('review_gateway') or gateway_tables(state) or state.get('gateway_rules'))

def review_network(state, now=None):
    if not needs_review(state):
        return
    if now is None:
        reason = '旧服务曾被强制终止' if state.get('forced_stop') else '安装前已有网关规则'
        info(accent(f'提醒  {reason}，卸载时将单独核对网关和 IPv4 转发。','33'))
        return
    info(accent(f"提醒  安装前的网络状态可能包含旧配置，请复核 ip_forward={now['forward']}。",'33'))
    for table in sorted(gateway_tables(now) & gateway_tables(state)):
        info(f'  原有网关表仍在，请检查 nft list table ip {table}')
    count = now.get('gateway_rules')
    if count and count <= (state.get('gateway_rules') or 0):
        info(f'  仍有 {count} 条 tsubasa-gw 规则，请检查 iptables -t nat -S POSTROUTING')
    if count is None and state.get('gateway_rules') is None:
        info('  无法核对 iptables，请检查旧服务是否有遗留 NAT 规则。')

def net_report(state):
    issues = []
    try:
        if ' 10.9.0.1/24 ' in out('ip','-o','-4','addr','show'):
            issues.append('隧道地址仍存在')
        if out('ip','-4','route','show','exact',str(NETWORK)):
            issues.append('隧道路由仍存在')
        if out('ss','-Huan','sport = :'+str(state['port'])):
            issues.append('原 UDP 端口仍有进程使用')
        now = snapshot()
        review_network(state, now)
        for table in sorted(gateway_tables(now) - gateway_tables(state)):
            if table == 'tsubasa_gw' and 'gateway_tables' not in state:
                info('提醒：发现旧版网关表 ip tsubasa_gw，缺少安装前记录，请核实归属。')
            else:
                issues.append(f'发现新增网关表 ip {table}，请核实归属')
        before, after = state.get('gateway_rules'), now.get('gateway_rules')
        if after is None and before is not None:
            info('提醒：当前无法读取 iptables NAT 规则，请手动复核。')
        elif after and before is None:
            info('提醒：发现 tsubasa-gw NAT 规则，缺少安装前记录，请核实归属。')
        elif after and after > before:
            issues.append('新增的 tsubasa-gw NAT 规则仍存在，请用 iptables -t nat -S POSTROUTING 复核')
        if not needs_review(state) and now['forward'] != state['forward']:
            info(f"提醒：ip_forward 与安装前不同（原值 {state['forward']}），请复核。")
        if now['nft'] != state['nft']:
            info('提醒：nftables 规则有变化，请用 nft -s list ruleset 复核。')
    except (OSError, RuntimeError) as exc:
        issues.append(f'未能完成网络检查：{exc}')
    for issue in issues:
        info('注意：'+issue+'。不会覆盖其他服务的网络设置。')
    return not issues

def startup_hint():
    # Inspect before a restart or reset-failed discards the last exit status.
    try:
        status = ctl('show','-p','ExecMainStatus','--value',SERVICE,check=False,quiet=True).stdout.strip()
    except OSError:
        return
    reason = {'226':'NAMESPACE（命名空间）','219':'CGROUP（控制组）'}.get(status)
    if reason:
        info(f'systemd 报告 {status}/{reason}。请查看 journalctl -u tsubasa -n 50。')
        info('容器请向宿主机管理员核对命名空间、嵌套及 cgroup 权限。未自动关闭加固。')

def health(listen, wait=True):
    # Check the actual MainPID, not merely an active unit or unrelated socket.
    for _ in range(12 if wait else 1):
        if wait:
            time.sleep(1)
        pid = out('systemctl','show','-p','MainPID','--value',SERVICE)
        if pid.isdecimal() and int(pid)>0 and active():
            if f'pid={pid},' in out('ss','-Hlunp','sport = :'+str(listen)):
                if not wait:
                    return
                time.sleep(1)
                if active() and pid == out('systemctl','show','-p','MainPID','--value',SERVICE):
                    return
    raise RuntimeError('未确认核心稳定监听，请查 journalctl -u tsubasa -n 50。')

def guard_new(legacy=False):
    for p in [ROOT,UNIT,ENABLED] + ([] if legacy else OLD):
        require(not os.path.lexists(p), f'发现已有路径 {p}，不覆盖、不接管。')
    require(ctl('show','-p','LoadState','--value',SERVICE,check=False).stdout.strip()=='not-found',
            '已有同名服务，请先核实。')
    for d in ['/etc/systemd/system','/run/systemd/system','/usr/lib/systemd/system']:
        require(not (Path(d)/(SERVICE+'.d')).exists(),'发现同名服务的额外配置。')

def service_details():
    # Do not display ExecStart arguments: older deployments may pass a password.
    hooks = ('ExecCondition','ExecStartPre','ExecStartPost','ExecStop','ExecStopPost')
    fields = ('Id,LoadState,ActiveState,FragmentPath,DropInPaths,NeedDaemonReload,'
              'MainPID,ControlPID,ExecStart,' + ','.join(hooks))
    result = ctl('show','--no-pager','--all','--property='+fields,SERVICE,check=False,quiet=True)
    data = {}
    for line in result.stdout.splitlines():
        key, sep, value = line.partition('=')
        if not sep:
            continue
        require(key not in data, '服务包含多条启动命令或重复属性，请核对 systemctl cat tsubasa。')
        require(key not in hooks or not value.strip(),
                '服务含额外的启动或停止命令，无法自动处理。请核对 systemctl cat tsubasa。')
        data[key] = value
    require(data.get('LoadState') in ('loaded','not-found') and data.get('ActiveState'),
            '无法确认服务状态，请检查 systemctl status tsubasa。')
    return data

def is_stopped(data):
    return (data.get('ActiveState') in ('inactive','failed')
            and data.get('MainPID','0') == '0' and data.get('ControlPID','0') == '0')

def inspect_unit():
    data = service_details()
    if data['LoadState'] == 'not-found' and not os.path.lexists(UNIT):
        require(is_stopped(data),'服务文件缺失但进程仍在，拒绝操作。')
        return None, data
    require(data.get('LoadState') == 'loaded' and data.get('Id') == SERVICE
            and data.get('FragmentPath') == str(UNIT)
            and UNIT.is_file() and not UNIT.is_symlink(),
            f'服务来源不明或不是常规文件，请先查看 systemctl cat {SERVICE}。')
    meta = UNIT.stat()
    require(meta.st_uid == 0 and not meta.st_mode & 0o022, '服务文件属主或写入权限不安全。')
    require(not data.get('DropInPaths') and data.get('NeedDaemonReload') == 'no',
            '存在额外配置或服务定义尚未重载，请先核对 systemctl cat tsubasa。')
    command = data.get('ExecStart','').strip()
    require(command.startswith('{') and command.endswith('}') and command.count('{') == 1,
            '无法确认唯一的启动命令，请核对 systemctl cat tsubasa。')
    starts = re.findall(r'^\{\s*path=([^;\s]+)\s*;',command)
    require(len(starts)==1 and re.fullmatch(r'/(?:[\w.+-]+/)*tsubasa(?:-tun|-server)?', starts[0]),
            '未识别到直接启动的 Tsubasa 核心，不处理同名服务。请核对 systemctl cat tsubasa。')
    return (meta.st_dev, meta.st_ino, digest(UNIT), starts[0]), data

def show_conflict(identity, data):
    heading('检测到已有 Tsubasa 服务')
    info(f'  服务文件  {UNIT}')
    if identity:
        info(f"  核心路径  {identity[-1]}")
        info(f"  当前状态  {data['ActiveState']}  ·  PID {data.get('MainPID','0')}")
    else:
        info(f'  仅发现失效的自启链接  {ENABLED}')

def wait_stopped(seconds):
    deadline = time.monotonic()+seconds
    while True:
        if is_stopped(service_details()):
            return True
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.5)

def force_stop(identity):
    current, data = inspect_unit()
    require(current == identity and identity, '服务已变化，取消停止。')
    if is_stopped(data):
        return False
    info('正在停止服务，最多等待 30 秒…')
    ctl('stop','--no-block',SERVICE)
    if not wait_stopped(30):
        current, data = inspect_unit()
        require(current == identity, '服务定义已变化，拒绝强制结束。')
        if not is_stopped(data):
            info('正常停止超时，仅对 tsubasa.service 发送 SIGKILL。请复核网关和转发规则。')
            ctl('kill','--signal=SIGKILL',SERVICE,check=False)
            require(wait_stopped(10), '服务仍未停止，保留原有文件。请检查 journalctl -u tsubasa -n 50。')
            return True
    return False

def stop_command():
    identity, data = inspect_unit()
    if identity and os.path.lexists(ROOT):
        require(known_unit(load_state()), '服务文件与托管记录不符，拒绝停止。')
    if not identity or is_stopped(data):
        info('服务已停止或未安装，无需操作。')
        return
    show_conflict(identity,data)
    if ask('停止此服务？超时将强制终止，保留配置和自启设置 [y/N]：').lower() != 'y':
        info('已取消。')
        return
    force_stop(identity)
    info('服务已停止，配置和自启设置已保留。恢复运行请执行 systemctl start tsubasa。')

def legacy_check():
    require(not os.path.lexists(ROOT), '管理目录已出现，取消迁移。')
    if os.path.lexists(ENABLED):
        require(points_to(ENABLED, UNIT),'自启链接指向其他服务，拒绝操作。')
    for folder in [UNIT.parent,Path('/run/systemd/system'),Path('/usr/lib/systemd/system')]:
        require(not os.path.lexists(folder/(SERVICE+'.d')), '检测到额外服务配置，拒绝自动迁移。')
    identity, data = inspect_unit()
    enabled = str(ENABLED.readlink()) if os.path.lexists(ENABLED) else None
    require(identity or enabled is not None, '冲突文件已消失，请重新执行安装。')
    return (identity,enabled), data

@contextmanager
def retire_legacy(plan):
    if plan is None:
        yield False
        return
    current, data = legacy_check()
    require(current == plan, '旧服务在确认后已变化，取消迁移。')
    identity, enabled = plan
    was_running = not is_stopped(data)
    backup = Path(tempfile.mkdtemp(prefix='.tsubasa-backup-',dir=UNIT.parent))
    moved = []
    stopped = forced = False
    try:
        if identity:
            forced = force_stop(identity)
            stopped = True
        current, data = legacy_check()
        require(current == plan and is_stopped(data),'旧服务发生变化或已重新启动，取消迁移。')
        if data['ActiveState'] == 'failed':
            ctl('reset-failed',SERVICE)
        for path, name in [(ENABLED,'autostart.bak'),(UNIT,'tsubasa.service.bak')]:
            if os.path.lexists(path):
                destination = backup/name
                path.rename(destination)
                moved.append((path,destination))
        info(f'旧服务备份  {backup}')
        ctl('daemon-reload')
        guard_new(legacy=True)
        yield forced
    except BaseException as exc:
        try:
            require(not os.path.lexists(ROOT),'新安装目录仍存在，拒绝覆盖。')
            for path, saved in reversed(moved):
                require(not os.path.lexists(path),f'{path} 已被占用。')
                saved.rename(path)
            if moved:
                ctl('daemon-reload')
            if stopped and was_running:
                require(inspect_unit()[0] == identity,'原服务身份发生变化。')
                ctl('start',SERVICE)
                require(active(),'原服务未恢复运行。')
            if moved or stopped:
                info('已恢复原有服务文件和自启设置。')
        except Exception as recovery:
            raise RuntimeError(f'安装中止（{exc}），恢复未完成：{recovery} 请核对 {backup}') from exc
        finally:
            try:
                backup.rmdir()
            except OSError:
                pass
        raise

def known_unit(state):
    if UNIT.is_symlink() or not UNIT.is_file():
        return False
    expected = state.get('unit_sha256')
    if expected:
        return UNIT.read_bytes().startswith(f'# {MARK}\n'.encode()) and digest(UNIT) == expected
    return UNIT.read_bytes() == LEGACY_UNIT.encode()

def load_state():
    require(ROOT.is_dir() and not ROOT.is_symlink() and ROOT.stat().st_uid==os.geteuid()
            and ROOT.stat().st_mode & 0o077 == 0, '管理目录不属于 root 或权限不是私有。')
    require(STATE.is_file() and not STATE.is_symlink() and STATE.stat().st_uid == os.geteuid()
            and STATE.stat().st_mode & 0o077 == 0, '安装记录缺失或权限异常，拒绝接管。')
    state = json.loads(STATE.read_text())
    require(isinstance(state, dict) and all(k in state for k in
            ('owner','version','port','sha256','forward','nft')), '安装记录不完整，请检查 manager.json。')
    require(state['owner']==MARK and type(state['port']) is int and 1<=state['port']<=65535,
            '安装记录不匹配。')
    require(not UNIT.is_symlink(), '服务文件已变成符号链接，停止。')
    for path in [CORE,CONF,ENV]:
        require(not path.is_symlink(),f'发现符号链接 {path}，停止。')
    return state

def check_files(state):
    require(UNIT.is_file() and digest(CORE)==state['sha256'],'核心或服务文件已变更，停止。')
    require(tomllib.loads(CONF.read_text()).get('listen')==f":{state['port']}",
            '监听端口与安装记录不一致。')
    require(ENV.is_file() and ENV.stat().st_uid == os.geteuid()
            and ENV.stat().st_mode & 0o077 == 0,'密码文件不存在、属主异常或权限过宽。')

def service_origin():
    load = ctl('show','-p','LoadState','--value',SERVICE,check=False).stdout.strip()
    if load == 'not-found':
        return ''
    require(load, '无法读取 systemd 服务状态。')
    fragment = out('systemctl','show','-p','FragmentPath','--value',SERVICE)
    require(not fragment or fragment == str(UNIT), '服务来自其他目录，拒绝操作。')
    require(not out('systemctl','show','-p','DropInPaths','--value',SERVICE),
            '发现额外的 systemd 覆盖配置，请先核对。')
    return fragment

def stop():
    ctl('stop', SERVICE)
    require(out('systemctl','show','-p','MainPID','--value',SERVICE)=='0' and not active(),
            '服务未停止，保留所有安装文件。')

def clear_staging():
    # Only interrupted work in the private instance directory, never arbitrary trees.
    allowed = {'stage': {'sums','signature','author.der','release.tar.gz','new','old'},
               'verify': {SERVICE}}
    for path in ROOT.iterdir():
        if path.is_symlink() or path.is_mount():
            continue
        if re.fullmatch(r'\.ts-write-[a-z0-9_]{8}', path.name) and path.is_file():
            path.unlink()
            continue
        match = re.fullmatch(r'\.(stage|verify)-[a-z0-9_]{8}',path.name)
        if not match or not path.is_dir():
            continue
        for child in path.iterdir():
            if child.name in allowed[match[1]] and not child.is_symlink() and child.is_file():
                child.unlink()
        if not any(path.iterdir()):
            path.rmdir()

def remove(state):
    for path in (ENV,CONF,CORE,MANAGER):
        require(not os.path.lexists(path) or (not path.is_symlink() and path.is_file()),
                f'托管路径异常，未删除：{path}')
    if os.path.lexists(ENABLED):
        require(points_to(ENABLED, UNIT), '自启链接指向其他服务，未修改。')
    if os.path.lexists(UNIT):
        require(known_unit(state), '同名服务已被替换，已停止。')
    fragment = service_origin()
    if fragment:
        stop()
        ctl('reset-failed',SERVICE,check=False,quiet=True)
    else:
        require(not active(), '未能确认服务已停止。')
    # Remove only the Wants link created by this unit, including a dangling one.
    if points_to(ENABLED, UNIT):
        ENABLED.unlink()
    UNIT.unlink(missing_ok=True)
    ctl('daemon-reload')
    require(not os.path.lexists(ENABLED) and not os.path.lexists(UNIT) and not active(),'仍存在服务或自启链接，已保留管理目录。')
    if state.get('manager_sha256'):
        if state.get('shortcut') is True:
            if owned_shortcut(state):
                SHORT.unlink()
            elif os.path.lexists(SHORT):
                info(f'快捷命令已被替换，保留 {SHORT}。')
        MANAGER.unlink(missing_ok=True)
    for path in (ENV,CONF,CORE):
        path.unlink(missing_ok=True)
    clear_staging()
    STATE.unlink(missing_ok=True)
    remaining = list(ROOT.iterdir())
    if remaining:
        for path in remaining:
            info(f'未清理非托管路径 {str(path)!r}。')
    else:
        ROOT.rmdir()
    clean = net_report(state)
    return clean and not os.path.lexists(ROOT)

def server_text(listen):
    return f'''mode = "server"
listen = ":{listen}"
tun-addr = "10.9.0.1/24"
gateway = true
firewall = false
streams = true
fec = true
multi = true
'''

def install():
    source = read_source()
    plan = None
    if os.path.lexists(UNIT) or os.path.lexists(ENABLED):
        plan, data = legacy_check()
        show_conflict(plan[0],data)
        info('将备份旧服务和自启链接，保留旧程序及配置。新安装会生成新密码，旧客户端需重新导入。')
        if ask('停止旧服务（超时强制终止）并继续安装？[y/N]：').lower() != 'y':
            info('已取消，原服务未修改。')
            return
    else:
        guard_new()
    dependencies()
    if plan is None:
        check_network()
    while True:
        listen = port('服务端 UDP 监听端口',15300)
        if plan or not out('ss','-Huan','sport = :'+str(listen)):
            break
        info(f'UDP {listen} 已占用，请换一个端口。')
    endpoint = select_endpoint(listen)
    name, mixed = output_options(endpoint,{})
    tag = latest()
    info('官方最新正式版：'+tag)
    if not ROOT.parent.exists():
        ROOT.parent.mkdir(mode=0o755)
        ROOT.parent.chmod(0o755)
    with tempfile.TemporaryDirectory(prefix='.tsubasa-',dir=ROOT.parent) as tmp:
        stage = Path(tmp)
        new = download(stage,tag)
        with retire_legacy(plan) as forced:
            if plan:
                check_network()
                require(not out('ss','-Huan','sport = :'+str(listen)),f'UDP {listen} 仍被占用，请换端口。')
            state = dict(owner=MARK,version=tag,port=listen,endpoint=endpoint,devices=[endpoint[3]],
                         node_names={str(endpoint[3]):name},mixed_ports={str(endpoint[3]):mixed},
                         sha256=digest(new),
                         unit_sha256=hashlib.sha256(UNIT_TEXT.encode()).hexdigest(),**snapshot())
            if forced or needs_review(state):
                state.update(review_gateway=True, forced_stop=bool(forced))
                review_network(state)
            if plan is None:
                guard_new()
            else:
                guard_new(legacy=True)
            ROOT.mkdir(mode=0o700)
            try:
                save(STATE,json.dumps(state))
                shutil.copyfile(new, CORE)
                CORE.chmod(0o755)
                require(digest(CORE)==state['sha256'],'核心写入后校验失败。')
                save(ENV,'TSUBASA_PASSWORD='+secrets.token_hex(32)+'\n')
                save(CONF,server_text(listen))
                preflight(CORE, password())
                save(UNIT,UNIT_TEXT,0o644,exclusive=True)
                cmd('systemd-analyze','verify',UNIT)
                ctl('daemon-reload')
                ctl('enable','--now',SERVICE)
                health(listen)
                setup(state, source)
            except BaseException:
                if UNIT.is_file():
                    startup_hint()
                info('首次安装失败，尝试移除本次安装内容。')
                remove(state)
                raise
    info(f'本机监听已确认。请检查防火墙和云安全组允许 UDP {endpoint[1]} 到 UDP {listen}。')
    heading(f'安装完成  ·  {tag}')
    info(f'  管理菜单  {entry()}    重新导出  {entry()} export')
    show(endpoint,name,mixed)

def restart_change(state, apply, restore):
    restart_attempted = False
    try:
        apply()
        restart_attempted = True
        ctl('restart',SERVICE)
        health(state['port'])
    except BaseException as original:
        if restart_attempted:
            startup_hint()
        info(f'变更失败（{original or "操作中断"}），正在恢复。')
        try:
            restore()
            if restart_attempted:
                ctl('reset-failed',SERVICE,check=False,quiet=True)
                ctl('restart',SERVICE)
                health(state['port'])
        except BaseException as recovery:
            raise RuntimeError(f'原错误：{original!r}；恢复失败：{recovery!r}，请立即检查服务。') from original
        info('原配置已恢复监听。' if restart_attempted else '已恢复原文件，未重启服务。')
        raise

def maintain(state, action):
    check_files(state)
    require(known_unit(state) and service_origin(), '服务定义已变化或未加载，拒绝重启。')
    require(active(), '服务未启动，请先检查服务状态。')
    if action == 'rotate-key':
        require(CONF.read_text() == server_text(state['port']),
                '服务配置已定制，请先核实密码来源。')
        if ask('全部旧配置将失效，需重新导出。输入 ROTATE 确认：') != 'ROTATE':
            info('已取消。')
            return
        old, new = password(), secrets.token_hex(32)
        preflight(CORE, new)
        def write_key(key):
            save(ENV, 'TSUBASA_PASSWORD='+key+'\n')
        restart_change(state, lambda:write_key(new), lambda:write_key(old))
        info(f'共享密码已轮换。请用 {entry()} export 为每台设备重新导出。')
    else:
        old = UNIT.read_text()
        if old == UNIT_TEXT:
            info('服务已使用当前加固模板。')
            return
        require(old == LEGACY_UNIT, '不识别此版本的服务模板，未覆盖。')
        if ask('应用新版权限限制并重启服务？[y/N]：').lower() != 'y':
            info('已取消。')
            return
        preflight(CORE, password())
        with tempfile.TemporaryDirectory(prefix='.verify-',dir=ROOT) as tmp:
            candidate = Path(tmp) / SERVICE
            save(candidate, UNIT_TEXT, 0o644)
            cmd('systemd-analyze','verify',candidate)
        require(known_unit(state) and service_origin(), '预检期间服务定义已变化，取消加固。')
        def change(text, record):
            save(UNIT, text, 0o644)
            ctl('daemon-reload')
            save(STATE,json.dumps(record))
        updated = dict(state,unit_sha256=hashlib.sha256(UNIT_TEXT.encode()).hexdigest())
        restart_change(state, lambda:change(UNIT_TEXT,updated), lambda:change(old,state))
        info('已应用新版 systemd 权限限制。')

def update(state):
    check_files(state)
    require(known_unit(state) and service_origin(), '服务定义已变化或未加载，拒绝切换核心。')
    tag = latest()
    current, target = version(state['version']), version(tag)
    require(target >= current, f'拒绝降级至 {tag}。')
    if target == current:
        info(f'当前已是官方正式版 {tag}，核心校验通过。')
        return
    require(target[0]//10 == current[0]//10, '跨协议代际，已停止自动更新，请先核对客户端兼容性。')
    require(active(),'服务未启动，请先排查原服务。')
    dependencies()
    info(f"准备更新 {state['version']} → {tag}，保留密码及配置。")
    with tempfile.TemporaryDirectory(prefix='.stage-',dir=ROOT) as tmp:
        stage = Path(tmp)
        new = download(stage,tag)
        preflight(new, password())
        updated = dict(state,version=tag,sha256=digest(new))
        backup = stage/'old'
        os.link(CORE,backup)
        # Atomic rename leaves the running process on its original inode.
        # Keep the backup until the replacement passes its live health check.
        def switch():
            os.replace(new,CORE)
            save(STATE,json.dumps(updated))
        def restore():
            os.replace(backup,CORE)
            save(STATE,json.dumps(state))
        restart_change(state, switch, restore)
    info(f'已更新到 {tag}。')

def download_copies(state):
    # Only the recorded download and the currently invoked script are candidates.
    saved = state.get('download_path')
    candidates = [Path(saved)] if isinstance(saved, str) else []
    candidates.append(SCRIPT)
    copies = {}
    for path in dict.fromkeys(candidates):
        try:
            if not path.is_absolute() or path.name != MANAGER.name or path.is_symlink():
                continue
            path = path.resolve(strict=True)
            if path == MANAGER or not path.is_file():
                continue
            stat = path.stat()
            if digest(path) == state.get('manager_sha256'):
                copies[path] = (stat.st_dev, stat.st_ino)
        except (OSError, ValueError, RuntimeError):
            continue
    return copies

def uninstall(state):
    copies = download_copies(state)
    heading('全量卸载')
    info(accent('  永久删除服务、自启项、脚本、核心、密码和托管配置（含手动修改）。','31'))
    for path in copies:
        info(f'一并删除下载副本 {str(path)!r}')
    if ask('确认全量卸载？[y/N]：').lower() != 'y':
        info('已取消。')
        return
    clean = remove(state)
    verified = download_copies(state)
    for path, identity in copies.items():
        if not os.path.lexists(path):
            continue
        if verified.get(path) != identity:
            info(f'下载副本已变化，保留 {str(path)!r}。')
            clean = False
            continue
        try:
            path.unlink()
        except OSError as exc:
            info(f'下载副本删除失败：{exc}')
            clean = False
    require(clean,'服务已移除，仍有残留或检查未通过，请查看上方提示。')
    info('卸载完成。请撤销自行添加的安全组规则和端口映射。')

def menu():
    managed = not ROOT.is_symlink() and not STATE.is_symlink() and STATE.is_file()
    heading('Tsubasa Manager  v0.2.1')
    if managed:
        status = accent('运行中', '32') if active() else accent('已停止或异常', '33')
        info(f'  服务状态  {status}    选 4 查看详情')
    elif os.path.lexists(UNIT):
        info('  发现同名服务，选 1 核对后迁移。')
    else:
        info('  未找到安装记录，选 1 检查并安装。')
    first = '刷新管理脚本' if managed else '安装 Tsubasa'
    groups = [
        ('服务', [('1',first),('3','更新核心'),('4','查看状态')]),
        ('客户端', [('2','导出全部配置  ·  链接 / TOML / YAML'),
                    ('6','Mihomo 配置或节点'),('7','仅导出 Desk 链接')]),
        ('维护', [('8','停止服务  ·  超时强制停止'),('5','全量卸载')])]
    for title, items in groups:
        info(accent(f'\n  {title}  ─────────────────────────'))
        for key, label in items:
            color = {'5':'31','8':'33'}.get(key,'36')
            info(f'  {accent(key,color)}   {label}')
    info('\n  0   退出\n')
    actions = {'1':'install','2':'client','3':'update','4':'status','5':'uninstall',
               '6':'yaml','7':'link','8':'force-stop','0':'quit'}
    return actions[choose('请选择 [0]：', actions, '0')]

def lock_task(readonly):
    # Keep a stable inode across commands, including uninstall and immediate reinstall.
    fd = os.open(LOCK_FILE, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        st = os.fstat(fd)
        require(stat.S_ISREG(st.st_mode) and st.st_uid == 0 and st.st_nlink == 1
                and stat.S_IMODE(st.st_mode) == 0o600, f'管理锁异常，请检查 {LOCK_FILE} 的类型、属主和权限。')
        try:
            fcntl.flock(fd,(fcntl.LOCK_SH if readonly else fcntl.LOCK_EX)|fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError('另一个管理任务正在运行，请稍后重试。') from None
    except BaseException:
        os.close(fd)
        raise
    return fd

def main(argv):
    action = argv[0] if argv else 'menu'
    if action in ('mihomo','node'):
        val = argv[1] if len(argv) >= 2 else '10880'
        require(len(argv) <= 3 and valid_port(val), f'用法  {action} [SOCKS5 端口] [节点名]')
        show_yaml(int(val), snippet=action == 'node', interactive=False,
                  name=argv[2] if len(argv)==3 else 'Tsubasa')
        return
    require(len(argv)<=1,'每次只接受一个操作。')
    if action == 'menu':
        action = menu()
    if action == 'quit':
        return
    if action == 'yaml':
        snippet = choose('1 独立配置  /  2 已有配置加节点 [1]：', ('1','2'), '1') == '2'
        show_yaml(port('Yamabiko 本地 SOCKS5 端口',10880), snippet)
        return
    require(action in ('install','setup','export','client','link','update','status','uninstall','rotate-key','harden','force-stop'),
            '无效操作，请用 --help 查看。')
    fd = lock_task(action == 'status')
    try:
        manage(action)
    finally:
        os.close(fd)

def manage(action):
    if action == 'force-stop':
        stop_command()
        return
    if not os.path.lexists(ROOT):
        if action=='install':
            install()
        elif action in ('uninstall','status'):
            require(not any(os.path.lexists(p) for p in [UNIT,*OLD,ENABLED]) and not active(),
                    '存在非本工具托管的安装或同名服务，未删除。')
            info('未安装 Tsubasa。')
        else:
            raise RuntimeError('请先安装。')
        return
    state = load_state()
    if UNIT.is_file() and not known_unit(state):
        info('注意：服务文件与安装记录不符。可查看状态及导出，但不会自动替换、重启或删除该服务。')
    if action in ('setup','install'):
        check_files(state)
        setup(state)
        info('管理脚本已刷新，核心、密码及配置保持不变。')
        if known_unit(state) and UNIT.read_text() == LEGACY_UNIT:
            info(f'旧版服务可用 {entry()} harden 应用权限限制，需重启。')
    elif action in ('harden','rotate-key'):
        maintain(state, action)
    elif action=='status':
        heading('服务状态')
        status = ctl('is-active',SERVICE,check=False).stdout.strip()
        label = {'active':'运行中','inactive':'已停止','failed':'启动或运行失败',
                 'activating':'启动中','deactivating':'停止中'}.get(status,status or '未知')
        info(f"  服务状态  {label}")
        info(f"  核心版本  {state['version']}")
        info(f"  监听端口  UDP {state['port']}")
        saved = installation_endpoint(state)
        if saved:
            info(f'  初始入口  {saved[0]}:{saved[1]}')
            info(f'  本地代理  127.0.0.1:{saved[2]}  ·  SOCKS5')
        info('  服务日志  journalctl -u tsubasa -n 50')
        review_network(state)
        check_files(state)
        require(active(),'服务当前未运行。')
        health(state['port'], wait=False)
        info('核心校验通过，UDP 监听正常。')
    elif action=='uninstall':
        uninstall(state)
    elif action=='update':
        update(state)
    elif action in ('export','client','link'):
        check_files(state)
        if not active():
            info('服务未运行，可导出配置，启动服务后才能连接。')
        used = devices(state)
        saved = installation_endpoint(state)
        endpoint = select_endpoint(state['port'], saved, used)
        if endpoint != saved and endpoint[3] in used:
            if ask('此编号已登记。确认给原设备重新导出？[y/N]：').lower() != 'y':
                info('已取消。')
                return
        name, mixed = output_options(endpoint,state,action == 'link')
        if action == 'link':
            link = share_link(password(), endpoint, name)
        names = state.get('node_names', {})
        names = dict(names) if isinstance(names,dict) else {}
        names[str(endpoint[3])] = name
        updated = dict(state, devices=sorted(used | {endpoint[3]}), node_names=names)
        if not saved:
            updated['endpoint'] = list(endpoint)
        if mixed is not None:
            ports = state.get('mixed_ports', {})
            ports = dict(ports) if isinstance(ports,dict) else {}
            ports[str(endpoint[3])] = mixed
            updated['mixed_ports'] = ports
        if updated != state:
            save(STATE,json.dumps(updated))
        if action == 'link':
            show_link(link)
        else:
            show(endpoint,name,mixed)
    else:
        raise RuntimeError('不支持该操作。')

def interrupted(*_):
    raise KeyboardInterrupt()

if __name__=='__main__':
    try:
        for sig in (signal.SIGTERM,signal.SIGHUP):
            signal.signal(sig,interrupted)
        main(sys.argv[2:])
    except KeyboardInterrupt:
        info('已中断，请检查服务状态。')
        sys.exit(130)
    except Exception as e:
        info(accent('操作失败', '31') + f'  {e}')
        sys.exit(1)
PYTHON
}
run_manager "$@"
