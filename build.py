#!/usr/bin/env python3
"""Build with the Xcode command line tools. No external package manager needed."""
from pathlib import Path
import plistlib
import shutil
import sys
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent
WORK = ROOT / 'work'
OUTPUT_APP = ROOT / 'Flowflow.app'
STAGE = Path(tempfile.mkdtemp(prefix='flowflow-build-'))
APP = STAGE / 'Flowflow.app'
RESOURCES = APP / 'Contents/Resources'
MACOS = APP / 'Contents/MacOS'
BUNDLE_ID = 'local.flowflow.desktop'
SIGNING_CERTIFICATE = 'A3AAA1D08499EE402D53F2A3CE895AE9343A3245'
SIGNING_REQUIREMENT = f'identifier "{BUNDLE_ID}" and certificate leaf = H"{SIGNING_CERTIFICATE.lower()}"'
identity_listing = subprocess.run(['security', 'find-identity', '-v', '-p', 'codesigning'],
                                  capture_output=True, text=True, check=True).stdout
if SIGNING_CERTIFICATE not in identity_listing:
    raise SystemExit('The original Flowflow Local Code Signing identity is unavailable. No update was built.')

WORK.mkdir(exist_ok=True)
if APP.exists():
    shutil.rmtree(APP)
RESOURCES.mkdir(parents=True, exist_ok=True)
MACOS.mkdir(parents=True, exist_ok=True)
adapter = ROOT / 'Vendor/mediaremote-adapter'
framework = RESOURCES / 'MediaRemoteAdapter.framework'
framework.mkdir(exist_ok=True)
(framework / 'Resources').mkdir(exist_ok=True)
sources = [str(x) for folder in ['adapter', 'private', 'utility']
           for x in sorted((adapter / 'src' / folder).glob('*.m'))]
subprocess.run(['xcrun', 'clang', '-dynamiclib', '-fobjc-arc', '-fvisibility=default',
    '-mmacosx-version-min=15.0', '-I' + str(adapter / 'include'), '-I' + str(adapter / 'src'),
    '-framework', 'Foundation', '-framework', 'AppKit', '-framework', 'UniformTypeIdentifiers',
    *sources, '-o', str(framework / 'MediaRemoteAdapter')], check=True)
(framework / 'Resources/Info.plist').write_bytes(plistlib.dumps({
    'CFBundleExecutable': 'MediaRemoteAdapter', 'CFBundleIdentifier': 'local.flowflow.MediaRemoteAdapter',
    'CFBundlePackageType': 'FMWK', 'CFBundleVersion': '1'}))
shutil.copy2(adapter / 'bin/mediaremote-adapter.pl', RESOURCES)
shutil.copy2(adapter / 'LICENSE', RESOURCES / 'LICENSE-mediaremote-adapter.txt')
shutil.copy2(ROOT / 'LICENSE', RESOURCES / 'LICENSE-GPL-3.0.txt')
shutil.copytree(ROOT / 'Resources', RESOURCES, dirs_exist_ok=True)
subprocess.run(['xcrun', 'swiftc', '-disable-sandbox', '-swift-version', '5', '-O', '-parse-as-library',
    '-target', 'arm64-apple-macos15.0', '-lz', '-module-cache-path', str(WORK / 'swift-cache'),
    *[str(x) for x in sorted((ROOT / 'Sources').glob('*.swift'))],
    '-o', str(MACOS / 'Flowflow')], check=True)
subprocess.run(['xcrun', 'swiftc', '-disable-sandbox', '-swift-version', '5', '-O', '-target', 'arm64-apple-macos15.0', '-framework', 'AppKit', str(ROOT / 'Helper/Monitor.swift'), '-o', str(MACOS / 'FlowflowMonitor')], check=True)
icon_info = STAGE / 'icon-info.plist'
if '--reuse-icon' in sys.argv:
    # Explicit opt-in for a restricted build environment; use only if the icon is unchanged.
    previous_info = plistlib.loads((OUTPUT_APP / 'Contents/Info.plist').read_bytes())
    for name in ('AppIcon.icns', 'Assets.car'):
        shutil.copy2(OUTPUT_APP / 'Contents/Resources' / name, RESOURCES / name)
    icon_info.write_bytes(plistlib.dumps({key: previous_info[key] for key in
        ('CFBundleIconFile', 'CFBundleIconName') if key in previous_info}))
else:
    subprocess.run(['xcrun', 'actool', '--compile', str(RESOURCES), '--platform', 'macosx',
        '--minimum-deployment-target', '15.0', '--app-icon', 'AppIcon',
        '--output-partial-info-plist', str(icon_info), str(ROOT / 'AppIcon.icon')], check=True)
(APP / 'Contents/Info.plist').write_bytes(plistlib.dumps({
    **plistlib.loads(icon_info.read_bytes()),
    'CFBundleName': 'Flowflow', 'CFBundleDisplayName': 'Flowflow',
    'CFBundleIdentifier': BUNDLE_ID, 'CFBundleExecutable': 'Flowflow',
    'CFBundlePackageType': 'APPL', 'CFBundleShortVersionString': '1.1.319',
    'CFBundleVersion': '326', 'LSMinimumSystemVersion': '15.0',
    'NSAudioCaptureUsageDescription': 'Flowflow 在本机分析正在播放的音乐，显示底部频谱并让歌词随鼓点闪动。',
    'LSUIElement': True, 'NSHighResolutionCapable': True,
    'CFBundleDevelopmentRegion': 'zh-Hans', 'CFBundleLocalizations': ['zh-Hans'],
    'NSHumanReadableCopyright': 'Includes MeloX (GPL-3.0) and MediaRemote Adapter (BSD-3-Clause).',
}))
print('Code signing identity: Flowflow Local Code Signing', flush=True)
verify_signature = ['codesign', '--verify', '--deep', '--strict', str(APP)]
for attempt in range(3):
    for attribute in ['com.apple.FinderInfo', 'com.apple.ResourceFork', 'com.apple.fileprovider.fpfs#P']:
        subprocess.run(['xattr', '-rd', attribute, str(APP)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    signed = subprocess.run(['codesign', '--force', '--deep', '--sign', SIGNING_CERTIFICATE, str(APP)])
    if signed.returncode == 0:
        verified = subprocess.run(verify_signature)
        if verified.returncode == 0:
            break
else:
    raise RuntimeError("App signature did not pass verification after attribute cleanup")
subprocess.run(['codesign', '--verify', '-R=' + SIGNING_REQUIREMENT, str(APP)], check=True)
subprocess.run([str(MACOS / 'Flowflow'), '--self-test'], check=True)
if OUTPUT_APP.exists():
    shutil.rmtree(OUTPUT_APP)
subprocess.run(['ditto', '--norsrc', '--noextattr', '--noqtn', str(APP), str(OUTPUT_APP)], check=True)
shutil.rmtree(STAGE)
print(OUTPUT_APP)
