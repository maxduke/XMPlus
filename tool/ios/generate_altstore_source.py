#!/usr/bin/env python3
"""Generate an AltStore / SideStore v2 apps.json source from GitHub Releases."""
import argparse
import json
import os
from pathlib import Path
import re
import urllib.request


def fetch_releases(repo: str) -> list[dict]:
    url = f'https://api.github.com/repos/{repo}/releases?per_page=50'
    headers = {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'XMPlus-AltStore-Generator',
    }
    token = os.environ.get('GH_TOKEN') or os.environ.get('GITHUB_TOKEN')
    if token:
        headers['Authorization'] = f'Bearer {token}'
    request = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.loads(response.read().decode('utf-8'))


def pick_ipa_asset(assets: list[dict]) -> dict | None:
    ipa_assets = [
        asset for asset in assets
        if str(asset.get('name', '')).lower().endswith('.ipa')
    ]
    if not ipa_assets:
        return None
    for asset in ipa_assets:
        if 'ios-arm64-unsigned.ipa' in str(asset.get('name', '')).lower():
            return asset
    return ipa_assets[0]


def clean_release_notes(body: str | None, version: str) -> str:
    text = (body or '').replace('\r\n', '\n').strip()
    if not text:
        return f'XMPlus {version}'
    lines = text.splitlines()
    if lines and re.match(rf'^#{{1,3}}\s*v?{re.escape(version)}\s*$', lines[0].strip()):
        text = '\n'.join(lines[1:]).strip()
    return text or f'XMPlus {version}'


def build_source(
    repo: str,
    releases: list[dict],
    *,
    branch: str,
    min_os: str,
    max_versions: int,
) -> dict:
    candidates: list[tuple[str, dict, dict]] = []
    for release in releases:
        if release.get('draft'):
            continue
        asset = pick_ipa_asset(release.get('assets') or [])
        if asset is None:
            continue
        timestamp = release.get('published_at') or release.get('created_at') or ''
        candidates.append((timestamp, release, asset))

    candidates.sort(key=lambda item: item[0], reverse=True)
    versions: list[dict] = []
    for timestamp, release, asset in candidates[:max_versions]:
        tag = str(release.get('tag_name', '')).strip()
        ios_match = re.fullmatch(r'ios-v(\d+\.\d+\.\d+)-(\d+)', tag)
        version = ios_match.group(1) if ios_match else tag.removeprefix('v')
        if not version:
            continue
        asset_name = str(asset.get('name', ''))
        build_match = re.search(r'-b(\d+)-', asset_name)
        entry: dict = {
            'version': version,
            'date': timestamp,
            'localizedDescription': clean_release_notes(release.get('body'), version),
            'downloadURL': asset['browser_download_url'],
            'size': int(asset['size']),
            'minOSVersion': min_os,
        }
        if build_match:
            entry['buildVersion'] = build_match.group(1)
        digest = str(asset.get('digest') or '')
        if digest.startswith('sha256:'):
            entry['sha256'] = digest.removeprefix('sha256:')
        versions.append(entry)

    if not versions:
        raise SystemExit(f'No non-draft GitHub releases with .ipa assets found for {repo}')

    icon_url = f'https://raw.githubusercontent.com/{repo}/main/assets/branding/xmplus.png'
    return {
        'name': 'XMPlus',
        'identifier': 'teikengstudio.xmplus.source',
        'subtitle': 'XMPlus 喜马拉雅收听与下载客户端',
        'sourceURL': f'https://raw.githubusercontent.com/{repo}/{branch}/apps.json',
        'iconURL': icon_url,
        'tintColor': '#245C56',
        'apps': [
            {
                'name': 'XMPlus',
                'bundleIdentifier': 'teikengstudio.xmplus',
                'developerName': 'teikengstudio',
                'subtitle': '喜马拉雅收听与下载客户端',
                'localizedDescription': (
                    '喜马拉雅收听与离线下载客户端，支持后台音频播放、锁屏控制、听单同步与原格式离线缓存。'
                ),
                'iconURL': icon_url,
                'tintColor': '#245C56',
                'category': 'entertainment',
                'versions': versions,
                'appPermissions': {
                    'entitlements': [],
                    'privacy': {},
                },
            }
        ],
        'news': [],
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo', default=os.environ.get('GH_REPO', 'maxduke/XMPlus'))
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--branch', default='altstore')
    parser.add_argument('--min-os', default='15.0')
    parser.add_argument('--max-versions', type=int, default=20)
    args = parser.parse_args()

    releases = fetch_releases(args.repo)
    source = build_source(
        args.repo,
        releases,
        branch=args.branch,
        min_os=args.min_os,
        max_versions=args.max_versions,
    )
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(
        json.dumps(source, ensure_ascii=False, indent=2) + '\n',
        encoding='utf-8',
    )
    print(f"Generated {args.output} with {len(source['apps'][0]['versions'])} iOS version(s).")


if __name__ == '__main__':
    main()
