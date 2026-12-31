#!/usr/bin/env bash
# WhiteMitty/tsubasa-manager - Debian 12/13, Bash + Python standard library.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C.UTF-8
run_manager() {
    if (( EUID != 0 )); then echo '请用 root 运行。' >&2; return 1; fi
    if [[ ! -d /run/systemd/system ]]; then echo '需要正在运行的 systemd。' >&2; return 1; fi
    if ! command -v python3 >/dev/null; then
        case "${1:-menu}" in
            menu|install|'')
                apt-get update >&2
                DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3 >&2 ;;
            *) echo '请先安装 python3。' >&2; return 1 ;;
        esac
    fi
    umask 077
    exec python3 -I - "$0" "$@" <<'PYTHON'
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
import subprocess as sp
import sys
import tarfile
import tempfile
import time
import tomllib

ROOT = Path('/opt/tsubasa-manager')
SERVICE = 'tsubasa.service'
UNIT = Path('/etc/systemd/system') / SERVICE
CORE = ROOT / 'tsubasa-tun'
STATE = ROOT / 'manager.json'
CONF = ROOT / 'exit.toml'
ENV = ROOT / 'password.env'
OLD = [Path('/etc/tsubasa'), Path('/usr/local/bin/tsubasa-tun')]
RELEASES = 'https://github.com/AFK-in-RL/tsubasa/releases'
NETWORK = ipaddress.ip_network('10.9.0.0/24')
MARK = 'WhiteMitty/tsubasa-manager:1'
SCRIPT = Path(sys.argv[1]).absolute()
UNIT_TEXT = f"""# {MARK}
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

def info(msg):
    print(msg, file=sys.stderr, flush=True)

def require(ok, msg):
    if not ok:
        raise RuntimeError(msg)

def ask(prompt):
    with open('/dev/tty', 'r', encoding='utf-8') as tty:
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

def save(path, text, mode=0o600):
    # Write on the same filesystem before atomic replacement.
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        temp = Path(f.name)
        try:
            f.write(text.encode())
            f.flush()
            os.fchmod(f.fileno(), mode)
            os.fsync(f.fileno())
            os.replace(temp, path)
        finally:
            temp.unlink(missing_ok=True)

def port(prompt, default):
    while True:
        val = ask(f'{prompt} [{default}]：') or str(default)
        if re.fullmatch('[1-9][0-9]{0,4}', val) and int(val) <= 65535:
            return int(val)
        info('请输入 1 到 65535 的整数。')

def address(s):
    s = s.strip()
    if s.startswith('[') and s.endswith(']'):
        s = s[1:-1]
    ip = ipaddress.ip_address(s)
    if '%' in s or ip.is_loopback or ip.is_link_local or ip.is_multicast or ip.is_unspecified:
        raise ValueError('不可用的入口地址')
    return str(ip) if ip.version == 4 else f'[{ip}]'

def select_endpoint(listen):
    options = {}
    for family, site in [('4','api'), ('6','api6')]:
        p = cmd('curl','-q','-'+family,'-fsS','--max-time','5','--noproxy','*',
                f'https://{site}.ipify.org', check=False, quiet=True)
        try:
            if not p.returncode and str(ipaddress.ip_address(p.stdout.strip()).version) == family:
                options[family] = address(p.stdout)
        except ValueError:
            pass
    info('ipify 显示的是出口地址，请与 VPS 面板核对。NAT 或探测失败时选 m。')
    for code, val in options.items():
        info(f'  {code}) IPv{code}   {val}')
    while True:
        choice = ask('选择入口 4 / 6 / m 手动填写：')
        if choice in options:
            host = options[choice]
            break
        if choice.lower() == 'm':
            try:
                host = address(ask('IPv4 或 IPv6，不带端口，可带方括号：'))
                break
            except ValueError:
                pass
        info('无效地址或选项。')
    return host, port('公网 UDP 端口（无映射直接回车）',listen), port('本地 SOCKS5 端口',10880)

def render(key, endpoint):
    host, external, local = endpoint
    require(re.fullmatch('[a-f0-9]{64}',key), '密码格式异常，未输出。')
    return f'''password = "{key}"
exits = ["VPS={host}:{external}"]
mode = "proxy"
socks-listen = "127.0.0.1:{local}"
tun-addr = "10.9.0.2/24"

[route]
domestic = "none"

[fec]
enabled = true

[obfs]
enabled = true'''

def show(endpoint):
    raw = ENV.read_text().strip()
    require(raw.startswith('TSUBASA_PASSWORD='), '密码文件格式异常。')
    info('仅复制下方 TOML 到本地任意名称的 .toml 文件。内含密码，请勿公开。')
    print(render(raw.split('=',1)[1],endpoint))

def fetch(url, *options):
    return out('curl','-q','-fsSL','--proto','=https','--proto-redir','=https',
               '--max-redirs','8','--retry','3','--connect-timeout','12','--max-time','240',
               '-H','Cache-Control: no-cache',*options,url)

def latest():
    # Resolve once, then pin both artifacts to that exact release.
    url = fetch(RELEASES+'/latest','-o','/dev/null','-w','%{url_effective}')
    m = re.fullmatch(re.escape(RELEASES)+r'/tag/(v?[0-9]+(?:\.[0-9]+){1,3})/?', url)
    require(m,'无法验证官方 latest 的目标标签，已停止。')
    return m[1]

def download(folder, tag):
    arch = {'x86_64':'amd64','aarch64':'arm64','arm64':'arm64'}.get(platform.machine())
    require(arch,'只支持 amd64 或 arm64。')
    base = RELEASES + '/download/' + tag + '/'
    sums = fetch(base+'SHA256SUMS-'+tag.removeprefix('v'))
    candidates = []
    for line in sums.splitlines():
        m = re.fullmatch(r'([0-9a-fA-F]{64})\s+\*?(?:\./)?([A-Za-z0-9._+-]+)',line.strip())
        if m and m[2].endswith('linux-'+arch+'.tar.gz'):
            candidates.append((m[1].lower(),m[2]))
    require(len(candidates)==1,'版本清单缺少唯一的对应架构安装包。')
    expected, name = candidates[0]
    info(f'下载 {name}，核对同版本 SHA256…')
    archive = folder / 'release.tar.gz'
    fetch(base+name,'-o',archive)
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
    missing = [pkg for pkg, names in [('curl',['curl']),('iproute2',['ip','ss']),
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

def snapshot():
    data = {'forward':Path('/proc/sys/net/ipv4/ip_forward').read_text().strip()}
    rules = out('nft','-s','list','ruleset')
    data['nft'] = hashlib.sha256(rules.encode()).hexdigest()
    return data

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
        if now['forward'] != state['forward']:
            issues.append(f"ip_forward 与安装前不同（原值 {state['forward']}）")
        if now['nft'] != state['nft']:
            issues.append('nftables 与安装前不同，请用 nft -s list ruleset 复核')
    except (OSError, RuntimeError) as exc:
        issues.append(f'未能完成网络检查：{exc}')
    for issue in issues:
        info('注意：'+issue+'。不会覆盖其他服务的网络设置。')
    return not issues

def health(listen):
    # Check the actual MainPID, not merely an active unit or unrelated socket.
    for _ in range(12):
        time.sleep(1)
        pid = out('systemctl','show','-p','MainPID','--value',SERVICE)
        if pid.isdecimal() and int(pid)>0 and active():
            if f'pid={pid},' in out('ss','-Hlunp','sport = :'+str(listen)):
                time.sleep(1)
                if active() and pid == out('systemctl','show','-p','MainPID','--value',SERVICE):
                    return
    raise RuntimeError('未确认核心稳定监听，请查 journalctl -u tsubasa -n 50。')

def guard_new():
    for p in [ROOT,UNIT,*OLD,Path('/etc/systemd/system/multi-user.target.wants')/SERVICE]:
        require(not os.path.lexists(p), f'发现已有路径 {p}，不覆盖、不接管。')
    require(ctl('show','-p','LoadState','--value',SERVICE,check=False).stdout.strip()=='not-found',
            '已有同名服务，请先核实。')
    for d in ['/etc/systemd/system','/run/systemd/system','/usr/lib/systemd/system']:
        require(not (Path(d)/(SERVICE+'.d')).exists(),'发现同名服务的额外配置。')

def load_state():
    require(ROOT.is_dir() and not ROOT.is_symlink() and ROOT.stat().st_uid==os.geteuid()
            and ROOT.stat().st_mode & 0o077 == 0, '管理目录不属于 root 或权限不是私有。')
    require(STATE.is_file() and not STATE.is_symlink(), '没有本工具的安装记录，拒绝接管。')
    state = json.loads(STATE.read_text())
    require(state['owner']==MARK and type(state['port']) is int and 1<=state['port']<=65535,
            '安装记录不匹配。')
    require(not UNIT.is_symlink() and (not UNIT.exists() or UNIT.read_text()==UNIT_TEXT),
            '服务定义已变更，拒绝自动操作。')
    for path in [CORE,CONF,ENV]:
        require(not path.is_symlink(),f'发现符号链接 {path}，停止。')
    return state

def check_files(state):
    require(UNIT.is_file() and digest(CORE)==state['sha256'],'核心或服务文件已变更，停止。')
    require(tomllib.loads(CONF.read_text()).get('listen')==f":{state['port']}",
            '监听端口与安装记录不一致。')
    require(ENV.is_file() and ENV.stat().st_mode & 0o077 == 0,'密码文件不存在或权限过宽。')

def stop():
    ctl('stop', SERVICE)
    require(out('systemctl','show','-p','MainPID','--value',SERVICE)=='0' and not active(),
            '服务未停止，保留所有安装文件。')

def remove(state):
    if UNIT.exists():
        require(not UNIT.is_symlink() and UNIT.read_text()==UNIT_TEXT, '同名服务已被替换，已停止。')
        fragment = out('systemctl','show','-p','FragmentPath','--value',SERVICE)
        require(not fragment or fragment==str(UNIT),'服务来自其他目录，拒绝删除。')
        if fragment:
            stop()
        else:
            require(not active(),'无法确认原服务已停止。')
        ctl('disable',SERVICE)
        ctl('reset-failed',SERVICE,check=False,quiet=True)
        UNIT.unlink()
    else:
        require(not active(),'同名服务仍在运行。')
    ctl('daemon-reload')
    enabled = Path('/etc/systemd/system/multi-user.target.wants') / SERVICE
    require(not os.path.lexists(enabled) and not active(),'仍存在服务或自启链接，已保留管理目录。')
    for path in [ENV,CONF,CORE]:
        path.unlink(missing_ok=True)
    STATE.unlink(missing_ok=True)
    try:
        ROOT.rmdir()
    except OSError:
        info(f'保留含额外文件的目录 {ROOT}，请自行检查。')
    clean = net_report(state)
    return clean and not ROOT.exists()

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
    guard_new()
    dependencies()
    check_network()
    listen = port('服务端 UDP 监听端口',15300)
    require(not out('ss','-Huan','sport = :'+str(listen)), 'UDP 端口已占用。')
    endpoint = select_endpoint(listen)
    tag = latest()
    info('官方最新正式版：'+tag)
    ROOT.parent.mkdir(mode=0o755, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.tsubasa-',dir=ROOT.parent) as tmp:
        stage = Path(tmp)
        new = download(stage,tag)
        state = dict(owner=MARK,version=tag,port=listen,sha256=digest(new),**snapshot())
        guard_new()
        ROOT.mkdir(mode=0o700)
        try:
            save(STATE,json.dumps(state))
            os.replace(new,CORE)
            save(ENV,'TSUBASA_PASSWORD='+secrets.token_hex(32)+'\n')
            save(CONF,server_text(listen))
            save(UNIT,UNIT_TEXT,0o644)
            cmd('systemd-analyze','verify',UNIT)
            ctl('daemon-reload')
            ctl('enable','--now',SERVICE)
            health(listen)
        except BaseException:
            info('首次安装失败，尝试移除本次安装内容。')
            remove(state)
            raise
    info(f'本机监听已确认。请检查防火墙和云安全组允许 UDP {endpoint[1]} 到 UDP {listen}。')
    show(endpoint)

def update(state):
    check_files(state)
    tag = latest()
    if tag==state['version']:
        info(f'当前已是官方 latest {tag}，核心校验通过。')
        return
    require(active(),'服务未启动，请先排查原服务。')
    info(f"准备更新 {state['version']} → {tag}，保留密码及配置。")
    with tempfile.TemporaryDirectory(prefix='.tsubasa-',dir=ROOT.parent) as tmp:
        stage = Path(tmp)
        new = download(stage,tag)
        updated = dict(state,version=tag,sha256=digest(new))
        backup = stage/'old'
        os.link(CORE,backup)
        try:
            stop()
            os.replace(new,CORE)
            ctl('start',SERVICE)
            health(state['port'])
            save(STATE,json.dumps(updated))
        except BaseException:
            info('更新失败，恢复上一个核心与版本记录。')
            os.replace(backup,CORE)
            save(STATE,json.dumps(state))
            ctl('reset-failed',SERVICE,check=False,quiet=True)
            ctl('restart',SERVICE)
            health(state['port'])
            info('旧版已恢复监听。')
            raise
    info(f'已更新到 {tag}。')

def uninstall(state):
    info(f'将停止并删除 {SERVICE} 和 {ROOT} 下的核心、密码、配置及安装记录。')
    if ask('确认永久删除，请输入 DELETE：')!='DELETE':
        info('已取消。')
        return
    clean = remove(state)
    info('已移除托管文件。请撤销自行添加的安全组规则和端口映射。')
    if clean and SCRIPT.name=='tsubasa-manager.sh' and SCRIPT.is_file() and not SCRIPT.is_symlink():
        if ask(f'同时删除本次下载的脚本 {SCRIPT}？[y/N]：').lower()=='y':
            SCRIPT.unlink()
    require(clean,'仍有差异需要检查，详情见上方。')
    info('卸载检查通过。保留系统共享依赖及历史日志。')

def main(argv):
    require(sys.version_info >= (3,11),'需要 Debian 12/13 的 Python 3.11+。')
    require(len(argv)<=1,'每次只接受一个操作。')
    action = argv[0] if argv else 'menu'
    if action in ('--help','-h','help'):
        info('bash tsubasa-manager.sh [install|export|update|status|uninstall]')
        return
    if action=='menu':
        info('Tsubasa Manager   ·   Debian 12 / 13\n'
             '  1  安装官方最新正式版\n  2  导出 Yamabiko TOML\n'
             '  3  更新到官方 latest\n  4  查看状态\n  5  卸载\n  0  退出')
        actions={'1':'install','2':'export','3':'update','4':'status','5':'uninstall','0':'quit'}
        action=actions.get(ask('选择操作：'),'')
    if action=='quit':
        return
    require(action in ('install','export','update','status','uninstall'),'无效的操作，请用 --help 查看。')
    if not os.path.lexists(ROOT):
        if action=='install':
            install()
        elif action in ('uninstall','status'):
            require(not any(os.path.lexists(p) for p in [UNIT,*OLD,Path('/etc/systemd/system/multi-user.target.wants')/SERVICE]) and not active(),
                    '存在非本工具托管的安装或同名服务，未删除。')
            info('未安装，无需清理。')
        else:
            raise RuntimeError('请先安装。')
        return
    state = load_state()
    if action=='status':
        info(f"安装版本 {state['version']}，配置端口 UDP {state['port']}")
        info(ctl('status',SERVICE,'--no-pager','-l',check=False).stdout)
        check_files(state)
        require(active(),'服务当前未运行。')
    elif action=='uninstall':
        uninstall(state)
    elif action=='update':
        update(state)
    elif action=='export':
        check_files(state)
        health(state['port'])
        show(select_endpoint(state['port']))
    else:
        raise RuntimeError('已安装。导出配置选 2，更新到 latest 选 3。')

def interrupted(*_):
    raise KeyboardInterrupt()

if __name__=='__main__':
    try:
        for sig in (signal.SIGTERM,signal.SIGHUP):
            signal.signal(sig,interrupted)
        # Lock the download-independent directory inode, leaving no lockfile.
        fd=os.open('/run/systemd/system',os.O_RDONLY|os.O_DIRECTORY)
        fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        main(sys.argv[2:])
    except BlockingIOError:
        info('另一个管理任务正在运行。')
        sys.exit(1)
    except KeyboardInterrupt:
        info('已中断，请检查服务状态。')
        sys.exit(130)
    except Exception as e:
        info(f'操作失败：{e}')
        sys.exit(1)
PYTHON
}
run_manager "$@"