#!/usr/bin/env python3
"""构建并安装 iOS 真机包（iPhone / iPad）。

示例（在 code/ 目录下运行）：
  python3 tools/deploy_ios.py --device '<设备标识>' --launch
  python3 tools/deploy_ios.py --no-install
  python3 tools/deploy_ios.py --device '<设备标识>' --perf

脚本不保存设备或账号信息：
- Team ID 通过 --team-id 或环境变量 IOS_TEAM_ID 传入，也可从本机已有 Provisioning Profile 识别。
- Bundle ID、导出路径、应用名读取自 export_presets.cfg 中的 iOS 通用预设（可用 --bundle-id 覆盖）。

产物与中间文件统一放在仓库（code/）之外的 build/ 目录：
  <workspace>/build/ios/universal/<YYYYMMDD-HHMMSS>/
    ├── source/       临时项目副本（导出用，不修改源项目）
    ├── export/       Godot 导出的 Xcode 工程与 PCK
    ├── DerivedData/  Xcode 中间产物
    ├── <Scheme>.xcarchive  归档包
    ├── logs/         export / archive / install / launch 日志
    └── perf/         --perf 的评测结果（如执行）
"""

import argparse
import datetime
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[1]
WORKSPACE_ROOT = PROJECT_ROOT.parent
BUILD_ROOT = WORKSPACE_ROOT / 'build'
DEFAULT_GODOT = '/Applications/Godot/Godot.app/Contents/MacOS/Godot'
PROFILE_DIRS = (
    Path.home() / 'Library/Developer/Xcode/UserData/Provisioning Profiles',
    Path.home() / 'Library/MobileDevice/Provisioning Profiles',
)
PRESET_NAME = 'iOS'
BUILD_SUBDIR = 'universal'
WEAK_SYMBOLS = (
    'CADynamicRangeAutomatic',
    'CADynamicRangeConstrainedHigh',
    'CADynamicRangeHigh',
    'CADynamicRangeStandard',
    'MTLTensorDomain',
)
WEAK_STUBS = '''// Xcode 16.4: unavailable weak globals referenced by the Godot 4.8 Metal bindings in this GL build.
extern "C" {
__attribute__((weak)) const void *CADynamicRangeAutomatic = nullptr;
__attribute__((weak)) const void *CADynamicRangeConstrainedHigh = nullptr;
__attribute__((weak)) const void *CADynamicRangeHigh = nullptr;
__attribute__((weak)) const void *CADynamicRangeStandard = nullptr;
__attribute__((weak)) const void *MTLTensorDomain = nullptr;
}

'''
NATIVE_LIBS = (
    'native/combat/bin/libcombat.ios.template_release.arm64.a',
    'native/combat/bin/libgodot-cpp.ios.template_release.arm64.a',
)


def fail(message):
    raise SystemExit('错误：' + message)


def run(cmd, cwd=None, log_path=None, check=False):
    if log_path is not None:
        with open(log_path, 'w', encoding='utf-8', errors='replace') as log:
            log.write('$ ' + ' '.join(str(x) for x in cmd) + '\n\n')
            log.flush()
            result = subprocess.run([str(x) for x in cmd], cwd=cwd, stdout=log, stderr=subprocess.STDOUT)
    else:
        result = subprocess.run([str(x) for x in cmd], cwd=cwd)
    if check and result.returncode != 0:
        fail(f'命令失败（退出码 {result.returncode}）：' + ' '.join(str(x) for x in cmd))
    return result.returncode


def tail(path, lines=25):
    try:
        text = Path(path).read_text(encoding='utf-8', errors='replace')
    except OSError:
        return ''
    return '\n'.join(text.splitlines()[-lines:])


def unquote(value):
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] == '"':
        try:
            return plistlib.loads(f'<string>{value[1:-1]}</string>'.encode())[0]
        except Exception:
            return value[1:-1]
    return value


def parse_presets(path):
    sections = {}
    section = None
    for raw in path.read_text(encoding='utf-8').splitlines():
        line = raw.strip()
        if line.startswith('[') and line.endswith(']'):
            section = line[1:-1]
            sections.setdefault(section, {})
        elif section and '=' in line and not line.startswith(';'):
            key, value = line.split('=', 1)
            sections[section][key.strip()] = unquote(value)
    return sections


def find_preset(sections, preset_name):
    for key, values in sections.items():
        if re.fullmatch(r'preset\.\d+', key) and values.get('name') == preset_name:
            index = key.split('.')[1]
            options = sections.get(f'preset.{index}.options')
            if options is None:
                fail(f'预设 {preset_name} 缺少 [preset.{index}.options]')
            return index, values, options
    fail(f'export_presets.cfg 中找不到名为 {preset_name} 的 iOS 导出预设')


def patch_preset_file(path, index, team_id, bundle_id, export_path):
    lines = path.read_text(encoding='utf-8').splitlines()
    header = f'[preset.{index}.options]'
    try:
        start = next(i for i, line in enumerate(lines) if line.strip() == header)
    except StopIteration:
        fail(f'临时副本的 export_presets.cfg 缺少 {header}')
    end = next((i for i in range(start + 1, len(lines)) if lines[i].strip().startswith('[')), len(lines))
    block = lines[start + 1:end]

    def set_key(block, key, value, quote=True):
        pattern = re.compile(r'^\s*' + re.escape(key) + r'\s*=')
        replaced = False
        rendered = f'{key}="{value}"' if quote else f'{key}={value}'
        for i, line in enumerate(block):
            if pattern.match(line):
                block[i] = rendered
                replaced = True
        if not replaced:
            while block and not block[-1].strip():
                block.pop()
            block.append(rendered)

    set_key(block, 'application/app_store_team_id', team_id)
    if bundle_id:
        set_key(block, 'application/bundle_identifier', bundle_id)
    if export_path:
        set_key(block, 'export_path', export_path)
    lines = lines[:start + 1] + block + lines[end:]
    path.write_text('\n'.join(lines) + '\n', encoding='utf-8')


def decode_profile(path):
    result = subprocess.run(['security', 'cms', '-D', '-i', str(path)], capture_output=True)
    if result.returncode != 0 or not result.stdout:
        return None
    try:
        return plistlib.loads(result.stdout)
    except Exception:
        return None


def load_profiles():
    profiles = []
    for folder in PROFILE_DIRS:
        if not folder.is_dir():
            continue
        for path in sorted(folder.glob('*.mobileprovision')):
            data = decode_profile(path)
            if data:
                profiles.append((path, data))
    return profiles


def profile_matches_bundle(profile, bundle_id):
    entitlements = profile.get('Entitlements') or {}
    app_id = str(entitlements.get('application-identifier', ''))
    if app_id.endswith('.' + bundle_id):
        return True
    return app_id.endswith('.*') and bundle_id.startswith(app_id.rsplit('.', 1)[0] + '.')


def profile_not_expired(profile):
    expires = profile.get('ExpirationDate')
    if not isinstance(expires, datetime.datetime):
        return True
    return expires > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)


def find_team_id(explicit, preset_options, bundle_id):
    if explicit:
        return explicit
    env = os.environ.get('IOS_TEAM_ID', '').strip()
    if env:
        return env
    preset_team = preset_options.get('application/app_store_team_id', '').strip()
    if preset_team:
        return preset_team
    teams = []
    for _, profile in load_profiles():
        if profile_matches_bundle(profile, bundle_id):
            for team in profile.get('TeamIdentifier') or []:
                if team not in teams:
                    teams.append(team)
    if not teams:
        # 新 Bundle ID 尚无描述文件时，沿用本机已有描述文件所属的唯一团队。
        for _, profile in load_profiles():
            for team in profile.get('TeamIdentifier') or []:
                if team not in teams:
                    teams.append(team)
    if len(teams) == 1:
        return teams[0]
    if len(teams) > 1:
        fail('本机找到多个可用 Team ID（' + '、'.join(teams) + '），请用 --team-id 或 IOS_TEAM_ID 指定')
    fail('未找到签名 Team ID。请传 --team-id <TeamID> 或设置环境变量 IOS_TEAM_ID')


def resolve_device(selector):
    with tempfile.TemporaryDirectory() as tmp:
        json_path = Path(tmp) / 'devices.json'
        rc = run(['xcrun', 'devicectl', 'list', 'devices', '--json-output', str(json_path), '--quiet'])
        if rc != 0 or not json_path.exists():
            fail('无法读取已连接设备列表（xcrun devicectl list devices 失败）')
        devices = json.loads(json_path.read_text(encoding='utf-8')).get('result', {}).get('devices', [])
    needle = selector.strip().lower()
    matches = []
    for device in devices:
        props = device.get('deviceProperties') or {}
        hardware = device.get('hardwareProperties') or {}
        names = {
            str(device.get('identifier', '')).lower(),
            str(props.get('name', '')).lower(),
            str(hardware.get('udid', '')).lower(),
            str(hardware.get('serialNumber', '')).lower(),
        }
        if needle in names:
            matches.append({
                'id': device.get('identifier', ''),
                'udid': hardware.get('udid', ''),
                'name': props.get('name', ''),
                'platform': hardware.get('platform', ''),
                'booted': props.get('bootState', '') == 'booted',
                'developer_mode': props.get('developerModeStatus', ''),
            })
    if not matches:
        available = '、'.join((d.get('deviceProperties') or {}).get('name', '?') for d in devices) or '无'
        fail(f'找不到设备 “{selector}”。当前 devicectl 可见设备：{available}')
    if len(matches) > 1:
        fail(f'设备 “{selector}” 匹配到多台，请改用 UDID 或 devicectl 标识')
    device = matches[0]
    if not device['id']:
        fail('设备缺少 devicectl 标识')
    return device


def profile_has_device(bundle_id, udid):
    for _, profile in load_profiles():
        if not profile_matches_bundle(profile, bundle_id):
            continue
        if not profile_not_expired(profile):
            continue
        if udid in (profile.get('ProvisionedDevices') or []):
            return True
    return False


def embedded_profile_has_device(app_path, bundle_id, udid):
    data = decode_profile(app_path / 'embedded.mobileprovision')
    if not data:
        return False
    return profile_matches_bundle(data, bundle_id) and udid in (data.get('ProvisionedDevices') or [])


def patch_dummy_cpp(path):
    if not path.exists():
        return False
    text = path.read_text(encoding='utf-8')
    if 'CADynamicRangeAutomatic' in text:
        return False
    marker = '// Godot Plugins'
    if marker in text:
        text = text.replace(marker, WEAK_STUBS + marker, 1)
    else:
        text = text.rstrip() + '\n\n' + WEAK_STUBS
    path.write_text(text, encoding='utf-8')
    return True


def build_with_weak_symbol_retry(cmd, cwd, log_path, ios_dir, scheme, label):
    """Xcode 16.4 链接 Godot 4.8 iOS 模板时可能缺少弱符号；仅在失败日志命中时注入 dummy.cpp 并重试。"""
    rc = run(cmd, cwd=cwd, log_path=log_path)
    if rc == 0:
        return 0
    text = log_path.read_text(encoding='utf-8', errors='replace')
    if 'Undefined symbols' in text and any(sym in text for sym in WEAK_SYMBOLS):
        if patch_dummy_cpp(ios_dir / scheme / 'dummy.cpp'):
            failed_log = log_path.with_name(log_path.stem + '-link-failed.log')
            shutil.copyfile(log_path, failed_log)
            print(f'检测到 Xcode 16.4 与 Godot 4.8 模板的弱符号链接问题，已注入 dummy.cpp 兼容补丁，重试 {label}…', flush=True)
            rc = run(cmd, cwd=cwd, log_path=log_path)
    return rc


def main():
    parser = argparse.ArgumentParser(description='构建并安装 iOS 真机包（iPhone / iPad）', formatter_class=argparse.RawDescriptionHelpFormatter,
                                     epilog=__doc__.split('\n\n', 1)[1])
    parser.add_argument('--device', help='设备名称、UDID 或 devicectl 标识（安装/启动/评测时必填）')
    parser.add_argument('--team-id', help='Apple 开发团队 ID，默认取环境变量 IOS_TEAM_ID 或本机描述文件')
    parser.add_argument('--bundle-id', help='覆盖预设中的 Bundle Identifier')
    parser.add_argument('--godot', default=os.environ.get('GODOT', DEFAULT_GODOT), help='Godot 4.8 可执行文件路径')
    parser.add_argument('--configuration', default='Release', help='Xcode 构建配置（默认 Release）')
    parser.add_argument('--work-dir', help='构建目录（默认在 ../build/ios/universal/<YYYYMMDD-HHMMSS>/ 新建）')
    parser.add_argument('--no-install', action='store_true', help='只导出并 archive，不安装到设备')
    parser.add_argument('--launch', action='store_true', help='安装后启动应用')
    parser.add_argument('--perf', action='store_true', help='安装后运行标准性能评测（keep/expand ×3 + long）')
    parser.add_argument('--build-native', action='store_true', help='先重新构建 iOS release 原生库')
    args = parser.parse_args()

    if (not args.no_install or args.launch or args.perf) and not args.device:
        parser.error('安装、启动或评测都需要 --device')
    if args.perf and args.no_install:
        parser.error('--perf 不能与 --no-install 同时使用')

    preset_name = PRESET_NAME
    presets_path = PROJECT_ROOT / 'export_presets.cfg'
    if not presets_path.exists():
        fail(f'找不到 {presets_path}')
    index, preset, options = find_preset(parse_presets(presets_path), preset_name)
    export_path = preset.get('export_path', '').strip()
    if not export_path:
        fail(f'预设 {preset_name} 未设置 export_path')
    bundle_id = (args.bundle_id or options.get('application/bundle_identifier') or '').strip()
    if not bundle_id:
        fail(f'预设 {preset_name} 未设置 application/bundle_identifier')
    display_name = options.get('application/name') or 'Voyager'

    godot = args.godot
    if not Path(godot).exists():
        found = shutil.which('godot') or shutil.which('godot4')
        if not found:
            fail(f'找不到 Godot：{godot}，请用 --godot 或环境变量 GODOT 指定 4.8 可执行文件')
        godot = found

    device = resolve_device(args.device) if args.device else None
    team_id = find_team_id(args.team_id, options, bundle_id)

    if args.build_native or any(not (PROJECT_ROOT / lib).exists() for lib in NATIVE_LIBS):
        if not args.build_native:
            fail('缺少 iOS 原生库：' + '、'.join(lib for lib in NATIVE_LIBS if not (PROJECT_ROOT / lib).exists())
                 + '。请加 --build-native 重新构建，或按 native/combat/README.md 构建 iOS release 库')
        print('构建 iOS 原生库…', flush=True)
        run([sys.executable, 'native/combat/build.py', '--label', f'ios_{BUILD_SUBDIR}_release',
             'platform=ios', 'arch=arm64', 'ios_simulator=no', 'target=template_release'], cwd=PROJECT_ROOT, check=True)
        for lib in NATIVE_LIBS:
            if not (PROJECT_ROOT / lib).exists():
                fail(f'原生库构建后仍缺少 {lib}')

    if args.work_dir:
        work = Path(args.work_dir).expanduser().resolve()
        if work.exists() and any(work.iterdir()):
            fail(f'--work-dir 已存在且非空：{work}')
        work.mkdir(parents=True, exist_ok=True)
    else:
        stamp = datetime.datetime.now().strftime('%Y%m%d-%H%M%S')
        base = BUILD_ROOT / 'ios' / BUILD_SUBDIR
        work = base / stamp
        suffix = 2
        while work.exists():
            work = base / f'{stamp}-{suffix}'
            suffix += 1
        work.mkdir(parents=True)
    source_dir = work / 'source'
    export_dir = work / 'export'
    logs_dir = work / 'logs'
    for folder in (export_dir, logs_dir):
        folder.mkdir(parents=True, exist_ok=True)
    print(f'构建目录：{work}', flush=True)

    rsync = ['rsync', '-a', '--exclude', '/build/', '--exclude', '/.git/', '--exclude', '/.godot/perf_runs/',
             '--exclude', '.DS_Store', f'{PROJECT_ROOT}/', f'{source_dir}/']
    run(rsync, check=True)
    export_name = Path(export_path).name
    temp_export_path = f'../export/{export_name}'
    patch_preset_file(source_dir / 'export_presets.cfg', index, team_id, args.bundle_id, temp_export_path)

    print(f'Godot 导出预设 {preset_name} → {export_dir / export_name}', flush=True)
    rc = run([godot, '--headless', '--path', source_dir, '--export-release', preset_name, temp_export_path],
             log_path=logs_dir / 'export.log')
    if rc != 0:
        print(tail(logs_dir / 'export.log'), flush=True)
        fail(f'Godot 导出失败，完整日志：{logs_dir / "export.log"}')

    xcodeproj = export_dir / export_name
    if not xcodeproj.exists():
        fail(f'导出后找不到 {xcodeproj}')
    ios_dir = export_dir
    scheme = xcodeproj.stem
    pbxproj = xcodeproj / 'project.pbxproj'
    pbx_text = pbxproj.read_text(encoding='utf-8')
    pbx_text = pbx_text.replace('CODE_SIGN_IDENTITY = "Apple Distribution";', 'CODE_SIGN_IDENTITY = "Apple Development";')
    pbxproj.write_text(pbx_text, encoding='utf-8')

    destination = f'id={device["udid"]}' if device and device['udid'] else 'generic/platform=iOS'
    derived = work / 'DerivedData'
    archive_path = work / f'{scheme}.xcarchive'
    common = ['-project', xcodeproj.name, '-scheme', scheme, '-configuration', args.configuration,
              '-destination', destination, '-allowProvisioningUpdates', '-allowProvisioningDeviceRegistration',
              '-derivedDataPath', str(derived), f'INFOPLIST_KEY_CFBundleDisplayName={display_name}']

    if device:
        print(f'设备：{device["name"]}（{device["udid"] or device["id"]}）', flush=True)
        if not device['booted']:
            print('提示：设备当前未处于 booted 状态，构建可能失败。', flush=True)
        if device['developer_mode'] and device['developer_mode'] != 'enabled':
            print('提示：设备开发者模式未开启，真机运行需要开启。', flush=True)
        if not profile_has_device(bundle_id, device['udid']):
            print('描述文件尚未包含该设备，先触发 Xcode 注册设备…', flush=True)
            rc = build_with_weak_symbol_retry(['xcodebuild', *common, 'build'], ios_dir,
                                              logs_dir / 'register-build.log', ios_dir, scheme, '设备注册构建')
            if rc != 0:
                print(tail(logs_dir / 'register-build.log'), flush=True)
                fail(f'设备注册/构建失败，日志：{logs_dir / "register-build.log"}（检查 Xcode 是否已登录开发者账号）')

    print('归档 archive…', flush=True)
    archive_cmd = ['xcodebuild', *common, '-archivePath', str(archive_path), 'archive']
    archive_log = logs_dir / 'archive.log'
    rc = build_with_weak_symbol_retry(archive_cmd, ios_dir, archive_log, ios_dir, scheme, 'archive')
    if rc != 0:
        print(tail(archive_log), flush=True)
        fail(f'xcodebuild archive 失败，完整日志：{archive_log}')

    apps_dir = archive_path / 'Products' / 'Applications'
    app_path = apps_dir / f'{scheme}.app'
    if not app_path.exists():
        candidates = sorted(apps_dir.glob('*.app'))
        if not candidates:
            fail(f'archive 中找不到 .app：{apps_dir}')
        app_path = candidates[0]
    if device and not embedded_profile_has_device(app_path, bundle_id, device['udid']):
        fail(f'归档包内描述文件不包含设备 UDID，无法安装到 {device["name"]}。可尝试重新运行并确认 Xcode 已登录对应开发者账号')

    print(f'归档完成：{archive_path}', flush=True)
    print(f'Bundle ID：{bundle_id}　应用：{app_path.name}', flush=True)

    if args.no_install:
        print('已跳过安装（--no-install）。', flush=True)
        return 0

    print('安装到设备…', flush=True)
    result = subprocess.run(['xcrun', 'devicectl', 'device', 'install', 'app', '--device', device['id'], str(app_path)],
                            capture_output=True, text=True)
    (logs_dir / 'install.log').write_text(result.stdout + result.stderr, encoding='utf-8')
    if result.returncode != 0:
        print((result.stdout + result.stderr)[-2500:], flush=True)
        fail(f'安装失败，日志：{logs_dir / "install.log"}。请确认设备已解锁、已信任电脑，且描述文件包含该设备')
    print(f'安装成功：{bundle_id}', flush=True)

    if args.launch or args.perf:
        print('启动应用…', flush=True)
        result = subprocess.run(['xcrun', 'devicectl', 'device', 'process', 'launch', '--device', device['id'],
                                 '--terminate-existing', bundle_id], capture_output=True, text=True)
        (logs_dir / 'launch.log').write_text(result.stdout + result.stderr, encoding='utf-8')
        if result.returncode != 0:
            output = result.stdout + result.stderr
            print(output[-2500:], flush=True)
            if 'trust' in output.lower() or 'profile' in output.lower():
                print('提示：首次运行需在设备上手动信任开发者证书：设置 → 通用 → VPN 与设备管理 → 开发者 App → 信任。', flush=True)
            fail(f'启动失败，日志：{logs_dir / "launch.log"}')
        print('启动成功。', flush=True)

    if args.perf:
        print('开始性能评测（keep/expand 各 3 轮 + long，约 6–7 分钟，期间保持设备解锁）…', flush=True)
        runs = ['keep', 'expand', 'expand', 'keep', 'keep', 'expand', 'long']
        cmd = [sys.executable, 'tools/testing/run_ipad_showcase.py', '--device', device['id'], '--bundle', bundle_id, *runs]
        result = subprocess.run(cmd, cwd=PROJECT_ROOT, capture_output=True, text=True)
        print(result.stdout, flush=True)
        if result.stderr:
            print(result.stderr, file=sys.stderr, flush=True)
        if result.returncode != 0:
            fail('性能评测执行失败')
        lines = [line.strip() for line in result.stdout.splitlines() if line.strip()]
        perf_dir = lines[0] if lines else ''
        if perf_dir and Path(perf_dir).is_dir():
            target_perf = work / 'perf'
            shutil.move(perf_dir, target_perf)
            run([sys.executable, 'tools/testing/ipad_showcase.py', target_perf], cwd=PROJECT_ROOT, check=True)
            print(f'评测结果目录：{target_perf}', flush=True)

    print(f'完成。构建目录：{work}', flush=True)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
