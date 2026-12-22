#!/usr/bin/env python3
"""Configure the generated Flutter iOS scaffold for XMPlus CI builds."""
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
IOS_DIR = ROOT / 'ios'
RUNNER_DIR = IOS_DIR / 'Runner'
SWIFT_PLUGIN = Path(__file__).resolve().with_name('XmplusPlatformPlugin.swift')
AUDIO_PLUGIN = Path(__file__).resolve().with_name('IosAudioHandler.swift')
MEDIA_PLUGIN = Path(__file__).resolve().with_name('IosMediaHandler.swift')


def patch_app_delegate() -> None:
    app_delegate = RUNNER_DIR / 'AppDelegate.swift'
    if not app_delegate.is_file():
        raise SystemExit(f'Missing {app_delegate}')
    source = app_delegate.read_text(encoding='utf-8')
    plugin_code = SWIFT_PLUGIN.read_text(encoding='utf-8')
    audio_code = AUDIO_PLUGIN.read_text(encoding='utf-8')
    media_code = MEDIA_PLUGIN.read_text(encoding='utf-8')

    if 'XmplusPlatformPlugin' in source:
        return

    implicit_call = 'GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)'
    legacy_call = 'GeneratedPluginRegistrant.register(with: self)'

    if implicit_call in source:
        registration = (
            f'{implicit_call}\n'
            '    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "XmplusPlatformPlugin") {\n'
            '      XmplusPlatformPlugin.register(with: registrar)\n'
            '    }'
        )
        source = source.replace(implicit_call, registration, 1)
    elif legacy_call in source:
        registration = (
            f'{legacy_call}\n'
            '    if let registrar = self.registrar(forPlugin: "XmplusPlatformPlugin") {\n'
            '      XmplusPlatformPlugin.register(with: registrar)\n'
            '    }'
        )
        source = source.replace(legacy_call, registration, 1)
    else:
        raise SystemExit('Could not find GeneratedPluginRegistrant.register call in AppDelegate.swift')

    if 'import AudioToolbox' not in source:
        source = 'import AudioToolbox\n' + source
    if 'import AVFoundation' not in source:
        source = 'import AVFoundation\n' + source
    if 'import CryptoKit' not in source:
        source = 'import CryptoKit\n' + source
    if 'import UIKit' not in source:
        source = 'import UIKit\n' + source
    if 'import Flutter' not in source:
        source = 'import Flutter\n' + source

    source = (
        source.rstrip()
        + '\n\n'
        + plugin_code.strip()
        + '\n\n'
        + audio_code.strip()
        + '\n\n'
        + media_code.strip()
        + '\n'
    )
    app_delegate.write_text(source, encoding='utf-8')


def detect_min_ios_target() -> str:
    min_ver = (15, 0)
    candidates = []
    flutter_root = os.environ.get('FLUTTER_ROOT')
    if flutter_root:
        candidates.append(
            Path(flutter_root) / 'bin/cache/artifacts/engine/ios/Flutter.podspec'
        )
    candidates.append(IOS_DIR / 'Flutter' / 'Flutter.podspec')
    for podspec in candidates:
        if not podspec.is_file():
            continue
        m = re.search(r"platform\s*=\s*:ios\s*,\s*['\"]([0-9]+(?:\.[0-9]+)*)['\"]", podspec.read_text(encoding='utf-8'))
        if m:
            parts = tuple(int(x) for x in m.group(1).split('.')[:2])
            if len(parts) == 1:
                parts = (parts[0], 0)
            if parts > min_ver:
                min_ver = parts
    return f'{min_ver[0]}.{min_ver[1]}'


def patch_pbxproj(deployment_target: str) -> None:
    pbxproj = IOS_DIR / 'Runner.xcodeproj' / 'project.pbxproj'
    if not pbxproj.is_file():
        raise SystemExit(f'Missing {pbxproj}')
    text = pbxproj.read_text(encoding='utf-8')

    text = re.sub(
        r'PRODUCT_BUNDLE_IDENTIFIER\s*=\s*teikengstudio\.xmly[A-Za-z0-9_-]*\.RunnerTests;',
        'PRODUCT_BUNDLE_IDENTIFIER = teikengstudio.xmplus.RunnerTests;',
        text,
    )
    text = re.sub(
        r'PRODUCT_BUNDLE_IDENTIFIER\s*=\s*teikengstudio\.xmly[A-Za-z0-9_-]*;',
        'PRODUCT_BUNDLE_IDENTIFIER = teikengstudio.xmplus;',
        text,
    )
    text = re.sub(
        r'IPHONEOS_DEPLOYMENT_TARGET\s*=\s*[0-9.]+;',
        f'IPHONEOS_DEPLOYMENT_TARGET = {deployment_target};',
        text,
    )
    pbxproj.write_text(text, encoding='utf-8')


def patch_info_plist() -> None:
    plist_path = RUNNER_DIR / 'Info.plist'
    if not plist_path.is_file():
        raise SystemExit(f'Missing {plist_path}')
    with plist_path.open('rb') as f:
        data = plistlib.load(f)

    data['CFBundleDisplayName'] = 'XMPlus'
    data['UIFileSharingEnabled'] = True
    data['LSSupportsOpeningDocumentsInPlace'] = True
    data['ITSAppUsesNonExemptEncryption'] = False

    bg_modes = list(data.get('UIBackgroundModes', []))
    if 'audio' not in bg_modes:
        bg_modes.append('audio')
    data['UIBackgroundModes'] = bg_modes

    ats = dict(data.get('NSAppTransportSecurity', {}))
    ats['NSAllowsLocalNetworking'] = True
    data['NSAppTransportSecurity'] = ats

    schemes = list(data.get('LSApplicationQueriesSchemes', []))
    for scheme in ('https', 'http'):
        if scheme not in schemes:
            schemes.append(scheme)
    data['LSApplicationQueriesSchemes'] = schemes

    with plist_path.open('wb') as f:
        plistlib.dump(data, f, sort_keys=False)


def write_podfile(deployment_target: str) -> None:
    podfile = IOS_DIR / 'Podfile'
    podfile.write_text(
        f"""platform :ios, '{deployment_target}'

ENV['COCOAPODS_DISABLE_STATS'] = 'true'

project 'Runner', {{
  'Debug' => :debug,
  'Profile' => :release,
  'Release' => :release,
}}

def flutter_root
  generated_xcode_build_settings_path = File.expand_path(File.join('..', 'Flutter', 'Generated.xcconfig'), __FILE__)
  unless File.exist?(generated_xcode_build_settings_path)
    raise "#{{generated_xcode_build_settings_path}} must exist. If you're running pod install manually, make sure flutter pub get is executed first"
  end

  File.foreach(generated_xcode_build_settings_path) do |line|
    matches = line.match(/FLUTTER_ROOT\\=(.*)/)
    return matches[1].strip if matches
  end
  raise "FLUTTER_ROOT not found in #{{generated_xcode_build_settings_path}}. Try deleting Generated.xcconfig, then run flutter pub get"
end

require File.expand_path(File.join('packages', 'flutter_tools', 'bin', 'podhelper'), flutter_root)

flutter_ios_podfile_setup

target 'Runner' do
  use_frameworks!

  flutter_install_all_ios_pods File.dirname(File.realpath(__FILE__))
  target 'RunnerTests' do
    inherit! :search_paths
  end
end

post_install do |installer|
  installer.pods_project.targets.each do |target|
    flutter_additional_ios_build_settings(target)
    target.build_configurations.each do |config|
      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '{deployment_target}'
    end
  end
end
""",
        encoding='utf-8',
    )


def generate_app_icons() -> None:
    source_png = ROOT / 'assets' / 'branding' / 'xmplus.png'
    iconset = RUNNER_DIR / 'Assets.xcassets' / 'AppIcon.appiconset'
    contents_path = iconset / 'Contents.json'
    if not source_png.is_file() or not contents_path.is_file():
        return
    sips = shutil.which('sips')
    if not sips:
        return

    contents = json.loads(contents_path.read_text(encoding='utf-8'))
    for item in contents.get('images', []):
        filename = item.get('filename')
        size_str = item.get('size', '')
        scale_str = item.get('scale', '1x')
        if not filename or 'x' not in size_str:
            continue
        base_w = float(size_str.split('x', 1)[0])
        scale = float(scale_str.rstrip('x'))
        px = int(round(base_w * scale))
        dest = iconset / filename
        subprocess.run(
            [sips, '-z', str(px), str(px), str(source_png), '--out', str(dest)],
            check=True,
            stdout=subprocess.DEVNULL,
        )


def strip_media_kit_libs_audio() -> None:
    pubspec = ROOT / 'pubspec.yaml'
    text = pubspec.read_bytes().decode('utf-8')
    updated, count = re.subn(
        r'^[ \t]*media_kit_libs_audio:[ \t]*[^\r\n]*\r?\n',
        '',
        text,
        flags=re.M,
    )
    if count == 0:
        print('media_kit_libs_audio not present in pubspec.yaml; nothing to strip.')
        return
    pubspec.write_bytes(updated.encode('utf-8'))
    print(f'Stripped {count} media_kit_libs_audio entry from pubspec.yaml for iOS build.')


def strip_bundled_fonts() -> None:
    pubspec = ROOT / 'pubspec.yaml'
    text = pubspec.read_bytes().decode('utf-8')
    updated, fonts_count = re.subn(
        r'^[ \t]{2}fonts:[ \t]*\r?\n(?:(?:[ \t]{4,}[^\r\n]*|[ \t]*)(?:\r?\n|$))*',
        '',
        text,
        flags=re.M,
    )
    updated, lic_count = re.subn(
        r'^[ \t]*-[ \t]*licenses/fonts/HarmonyOS_Sans_SC_LICENSE\.txt[ \t]*(?:\r?\n|$)',
        '',
        updated,
        flags=re.M,
    )
    if fonts_count == 0 and lic_count == 0:
        print('Bundled fonts not present in pubspec.yaml; nothing to strip.')
        return
    pubspec.write_bytes(updated.encode('utf-8'))
    print(
        f'Stripped {fonts_count} fonts block and {lic_count} font license entry from pubspec.yaml for iOS build.'
    )


def main() -> None:
    args = sys.argv[1:]
    if '--strip-media-kit' in args or '--strip-fonts' in args:
        if '--strip-media-kit' in args:
            strip_media_kit_libs_audio()
        if '--strip-fonts' in args:
            strip_bundled_fonts()
        return
    if not IOS_DIR.is_dir():
        raise SystemExit(f'Missing generated {IOS_DIR} directory')
    deployment_target = detect_min_ios_target()
    patch_app_delegate()
    patch_pbxproj(deployment_target)
    patch_info_plist()
    write_podfile(deployment_target)
    generate_app_icons()
    print(f'Configured ios/ project for XMPlus (iOS {deployment_target}).')


if __name__ == '__main__':
    main()
