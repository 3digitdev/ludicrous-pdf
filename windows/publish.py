"""Attach the signed Windows update and downloads to the corresponding existing Mac release."""
import argparse
import json
import subprocess
from package import root, setup, portable, sums, sha, version
from update_sign import descriptor, prepare

repo = '3digitdev/ludicrous-pdf'
tag = 'v' + version
dist = root/'dist/windows'
mac = {f'Ludicrous-PDF-{version}-macOS-universal.dmg', 'Ludicrous.PDF.zip',
       'appcast.xml', 'SHA256SUMS.txt', 'INSTALL.md'}


def release():
    data = json.loads(subprocess.check_output(
        ['gh', 'api', f'repos/{repo}/releases/tags/{tag}']))
    if data['tag_name'] != tag or data['draft'] or data['prerelease']:
        raise SystemExit(f'Expected the published {tag} Mac release')
    assets = {a['name']: a['digest'] for a in data['assets'] if a['state'] == 'uploaded'}
    if not mac.issubset(assets):
        raise SystemExit(f'Missing Mac files for {tag}: {mac - assets.keys()}')
    return data['id'], assets


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--upload', action='store_true', help='Upload missing assets after checks')
    parser.add_argument('--sign', action='store_true',
                        help='Sign Windows update metadata locally on the release Mac')
    args = parser.parse_args()
    local = {f: sha(dist/f) for f in (setup, portable, sums)}
    if (dist/sums).read_text('ascii') != ''.join(f'{local[f]}  {f}\n' for f in (setup, portable)):
        raise SystemExit('Windows checksums do not match local files')
    prepare(dist, sign=args.sign)
    local[descriptor] = sha(dist/descriptor)
    if args.sign and not args.upload:
        print('Nothing uploaded.')
        return
    release_id, existing = release()
    missing = []
    for name, digest in local.items():
        if name not in existing:
            missing.append(name)
        elif existing[name] != 'sha256:' + digest:
            raise SystemExit(f'{name} already exists with different content. Refusing to overwrite.')
    print(f'{repo} {tag} (release {release_id}) verified. Missing assets: {missing}')
    if missing and not args.upload:
        return
    if missing:
        # Expose the signed update only after Setup and the other files exist.
        for name in missing:
            subprocess.run(['gh', 'release', 'upload', tag, '--repo', repo, name],
                           cwd=dist, check=True)
    current, after = release()
    if release_id != current or any(after.get(k) != v for k, v in existing.items()):
        raise SystemExit('Release or pre-existing asset changed during upload')
    for name, digest in local.items():
        if after.get(name) != 'sha256:' + digest:
            raise SystemExit(f'Failed to verify {name}')
        print(f'Verified {name} {digest}')
    print(f'https://github.com/{repo}/releases/tag/{tag}')


if __name__ == '__main__':
    main()
