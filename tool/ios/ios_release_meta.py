#!/usr/bin/env python3
"""Resolve iOS build/release metadata from pubspec.yaml and GITHUB_REF."""
import os
from pathlib import Path
import re


def main() -> None:
    pubspec = Path('pubspec.yaml')
    text = pubspec.read_text(encoding='utf-8')
    match = re.search(r'^version:[ \t]*(\d+\.\d+\.\d+)\+(\d+)[ \t]*$', text, re.M)
    if not match:
        raise SystemExit('pubspec.yaml must contain a stable base version: X.Y.Z+N')
    version, build = match.groups()
    ref = os.environ.get('GITHUB_REF', '')
    release_title = f'XMPlus {version}'
    prerelease = 'false'

    if ref.startswith('refs/tags/ios-v'):
        ios_tag = re.fullmatch(
            rf'refs/tags/ios-v({re.escape(version)})-(\d+)',
            ref,
        )
        if not ios_tag:
            raise SystemExit(
                f'iOS tag must be ios-v{version}-<N> matching pubspec.yaml, got {ref}'
            )
        revision = ios_tag.group(2)
        release_title = f'XMPlus {version} (iOS #{revision})'
    elif ref.startswith('refs/tags/'):
        identifier = r'(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)'
        tag = re.fullmatch(
            rf'refs/tags/v({re.escape(version)}(?:-{identifier}(?:\.{identifier})*)?)',
            ref,
        )
        if not tag:
            raise SystemExit(f'Tag must be v{version} or a valid prerelease of it')
        version = tag[1]
        release_title = f'v{version}'
        if '-' in version:
            prerelease = 'true'
            pubspec.write_text(
                text[: match.start()] + f'version: {version}+{build}' + text[match.end() :],
                encoding='utf-8',
            )

    lines = [
        f'version={version}',
        f'build={build}',
        f'release=xmplus@{version}+{build}',
        f'dist={build}',
        f'release_title={release_title}',
        f'prerelease={prerelease}',
    ]
    output_path = os.environ.get('GITHUB_OUTPUT')
    if output_path:
        with open(output_path, 'a', encoding='utf-8') as output:
            output.write('\n'.join(lines) + '\n')
    else:
        print('\n'.join(lines))


if __name__ == '__main__':
    main()
