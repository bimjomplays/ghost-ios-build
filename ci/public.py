"""Public-build metadata helpers. No local paths or account identities."""
import hashlib
import json
from pathlib import Path
import math
import os
import re
import plistlib

# XcodeGen's exact semantic Info.plist for the pinned project.yml (including
# its standard app defaults). Formatting/order may differ across hosts; values
# may not. Do not exempt arbitrary generated plists or change the app pin.
GLASS_GENERATED_INFO_DIGEST = '4fbee009b7bf091076a891913cd503b9743dddcede7745c7bea876e271976c31'

# One owner-authorized release, not a general release override. App bytes are
# the scoped Glass candidate; tooling/CI may change without changing that app.
GLASS_POLICY = 'owner-accepted-glass-1.19.9-timing-2026-10-31'
GLASS_APP_DIGEST = '6d1ed02e550fd9e561cbfc306d693adb0c304e8f5b7b5e9720ad05bba31facc8'
# Second, separately owner-authorized release (2026-12-08):
# the 1.19.9 Glass app plus the group-photo fix, pinned to its exact app bytes.
PHOTO_POLICY = 'owner-accepted-group-photo-1.19.10-timing-2026-12-08'
PHOTO_APP_DIGEST = '75d1dfece7a1cf046fcec908a3bc72d6190119b9d43c6da93c0868d8d2747e4c'
PHOTO_GENERATED_INFO_DIGEST = '0b94bd6f7a4aa4213bfc6b56f38820a4ff75a49b0f8ab3f7d10c684003addb14'
# Combined Glass, separately approved after the best-effort scroll fix (2026-12-10).
COMBINED_GLASS_POLICY = 'owner-accepted-combined-glass-1.20.0-timing-2026-12-10'
COMBINED_GLASS_APP_DIGEST = '70cc361a8c97a4712b64085004e610162c5ca594c717b2be42780c03f9e4bf38'
COMBINED_GLASS_GENERATED_INFO_DIGEST = 'b31a5ca4a42428607da9fe4b3f45eddcddd9a53a0a08cc8510ac25c1918c6b0d'
# 1.20.1 Apple Glass chat polish (a73), separately approved (2026-12-11).
CHAT_POLISH_POLICY = 'owner-accepted-chat-polish-1.20.1-timing-2026-12-11'
CHAT_POLISH_APP_DIGEST = '978a07f458d234e873026539d6c9b45f4baa00143883063cddd29de88e845dfc'
CHAT_POLISH_GENERATED_INFO_DIGEST = '0e66c6108976559c8cba1f4421fa95b0192e60e6c1adda48efc2f56b6e0b4150'
# 1.20.2 Apple Glass date headers + TikTok link cards (a74, a75), same owner OK as 1.20.1 (2026-12-11).
DATES_TIKTOK_POLICY = 'owner-accepted-dates-tiktok-1.20.2-timing-2026-12-11'
DATES_TIKTOK_APP_DIGEST = '657e63817bf48cd059cf2090af84c41a4474c9a25210af1ca7471cd95999c1c1'
DATES_TIKTOK_GENERATED_INFO_DIGEST = 'b616350a6ecc3d75fe89193626656142a591152fe9be69ec4999e7eefca5d6fe'
# 1.20.3 own-photo fix (a76), owner's bug report; same owner OK as 1.20.1 (2026-12-11).
OWN_PHOTO_POLICY = 'owner-accepted-own-photo-1.20.3-timing-2026-12-11'
OWN_PHOTO_APP_DIGEST = '3cd9bb0917fb9e1ad8a5eed5f5ac064b495150e9fe06cc4ce9a5b5614edfca3c'
OWN_PHOTO_GENERATED_INFO_DIGEST = '9e830ff662b2c03daa137e771336cfa09f0921b38015d119ea5b1fa57cf78e5f'
# Exactly one policy per marketing version; any other version keeps the default no-red rule.
OWNER_TIMING = {
    '1.19.9': {'policy': GLASS_POLICY, 'app': GLASS_APP_DIGEST, 'info': GLASS_GENERATED_INFO_DIGEST},
    '1.19.10': {'policy': PHOTO_POLICY, 'app': PHOTO_APP_DIGEST, 'info': PHOTO_GENERATED_INFO_DIGEST},
    '1.20.0': {'policy': COMBINED_GLASS_POLICY, 'app': COMBINED_GLASS_APP_DIGEST, 'info': COMBINED_GLASS_GENERATED_INFO_DIGEST},
    '1.20.1': {'policy': CHAT_POLISH_POLICY, 'app': CHAT_POLISH_APP_DIGEST, 'info': CHAT_POLISH_GENERATED_INFO_DIGEST},
    '1.20.2': {'policy': DATES_TIKTOK_POLICY, 'app': DATES_TIKTOK_APP_DIGEST, 'info': DATES_TIKTOK_GENERATED_INFO_DIGEST},
    '1.20.3': {'policy': OWN_PHOTO_POLICY, 'app': OWN_PHOTO_APP_DIGEST, 'info': OWN_PHOTO_GENERATED_INFO_DIGEST},
}
TIMING_CHECK = 'no scripted-scroll frame gap > 50ms'
BASE_FILES = 'build-userscripts.py presence.js snap-clean.js gifs-find.js userscripts-adapter.js background.js glass.css mobile.css glass.js gifs-show.js gif-picker.js gif-anim.js'.split()
GHOST_FILES = 'retention.js bridge.js network.js games.js snapfx.js whatsnew.js ui.js ui.css tiktok-page.js tiktok-dm-page.js tiktok-video-page.js'.split()


def json_digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(',', ':'), allow_nan=False).encode()).hexdigest()


class UniquePlist(dict):
    def __setitem__(self, key, value):
        if key in self:
            raise ValueError('duplicate generated plist key')
        super().__setitem__(key, value)


def owner_policy(version):
    if not isinstance(version, str) or version not in OWNER_TIMING:
        raise ValueError('no owner timing policy for this version')
    return OWNER_TIMING[version]


def marketing_version(root):
    found = re.search(r'CFBundleShortVersionString: "(\d+\.\d+\.\d+)"', (root / 'ios/project.yml').read_text())
    if not found:
        raise ValueError('missing real X.Y.Z marketing version')
    return found[1]


def application_digest(root, version='1.19.9'):
    info_digest = owner_policy(version)['info']
    h = hashlib.sha256()
    for f in sorted(root.rglob('*')):
        rel = f.relative_to(root).as_posix()
        included = (rel in BASE_FILES or rel == 'ios/project.yml' or rel in ['ghost/' + n for n in GHOST_FILES]
                    or rel.startswith(('ios/Sources/', 'ios/Resources/', 'ghost/games/')))
        generated = (f.parent == root / 'ios/Resources' and f.suffix == '.js'
                     and (f.name in ('hooks.js', 'ui.js') or f.name.startswith('ghost-')))
        if included and not generated:
            if f.is_symlink():
                raise ValueError('symlink in application scope')
            if f.is_file():
                if rel == 'ios/Sources/Info.plist':
                    try:
                        valid = json_digest(plistlib.loads(f.read_bytes(), dict_type=UniquePlist)) == info_digest
                    except (ValueError, TypeError, plistlib.InvalidFileException):
                        valid = False
                    if not valid:
                        raise ValueError('unexpected generated Info.plist for the exact owner-pinned application')
                    continue
                h.update(rel.encode() + b'\0' + f.read_bytes())
    return h.hexdigest()


def owner_scope(root, version):
    if application_digest(root, version) != owner_policy(version)['app']:
        raise ValueError(f'timing exception is only for the exact owner-pinned {version} application')


def glass_scope(root):
    owner_scope(root, '1.19.9')


def deferred_shape(d, version):
    required = {'policy', 'status', 'application_digest', 'run_id', 'evidence_digest', 'failures'}
    policy = OWNER_TIMING.get(version) if isinstance(version, str) else None
    if (not isinstance(d, dict) or set(d) != required or policy is None
            or d['policy'] != policy['policy'] or d['status'] != 'OWNER_ACCEPTED_DEFERRED'
            or d['application_digest'] != policy['app']
            or not isinstance(d['run_id'], str) or not re.fullmatch('[0-9a-f]{32}', d['run_id'])
            or not isinstance(d['evidence_digest'], str) or not re.fullmatch('[0-9a-f]{64}', d['evidence_digest'])
            or not isinstance(d['failures'], list) or not 1 <= len(d['failures']) <= 2):
        raise ValueError('invalid owner-deferred timing disclosure')
    seen = set()
    for f in d['failures']:
        fields = {'case', 'scale', 'check', 'frames', 'over_budget', 'max_gap_ms', 'log_sha256', 'result_sha256'}
        if (not isinstance(f, dict) or set(f) != fields or f['case'] not in ('s1', 's08')
                or f['case'] in seen or f['scale'] != (1 if f['case'] == 's1' else 0.8)
                or f['check'] != TIMING_CHECK or type(f['frames']) is not int or f['frames'] <= 0
                or type(f['over_budget']) is not int or not 0 < f['over_budget'] <= f['frames']
                or type(f['max_gap_ms']) not in (int, float) or not math.isfinite(f['max_gap_ms']) or f['max_gap_ms'] <= 50
                or any(not isinstance(f[k], str) or not re.fullmatch('[0-9a-f]{64}', f[k]) for k in ('log_sha256', 'result_sha256'))):
            raise ValueError('invalid owner-deferred timing failure')
        seen.add(f['case'])


# Full gate result files: 44 before a72's iosglass suite (the pinned 1.19.x uploads), 46 with it (1.20.0), 48 since
# a73's chatpolish suite (1.20.1).
def timing_metadata(request, version):
    if 'deferred_timing' not in request:
        return {}
    if request.get('mode') not in ('full', 'release') or request.get('full_gate_results') not in (44, 46, 48) or request.get('linux_checks', 0) <= 0:
        raise ValueError('deferred timing requires complete full evidence')
    deferred_shape(request['deferred_timing'], version)
    return {'deferred_timing': request['deferred_timing'], 'linux_request_sha256': json_digest(request)}


def build_receipt(request, version, number, builds):
    return {'version': version, 'build': number, 'builds': builds,
            'native_runtime_tests': 'not configured; private Linux JS tests/rig are the behavior gate',
            'public_revision': os.environ['GITHUB_SHA'], 'workflow_run_id': os.environ['GITHUB_RUN_ID'],
            'export_digest': request['digest'], **timing_metadata(request, version)}


def build_number(run_number):
    if not 1 <= run_number <= 8999:
        raise ValueError('run number must be 1..8999; allocate a new build sequence before exhaustion')
    return str(1000 + run_number)


def processed_build(data, version, number):
    versions = {v['id']: v.get('attributes', {}).get('version') for v in data.get('included', []) if v.get('type') == 'preReleaseVersions'}
    for b in data.get('data', []):
        a = b.get('attributes', {})
        rel = b.get('relationships', {}).get('preReleaseVersion', {}).get('data') or {}
        if a.get('version') != number or versions.get(rel.get('id')) != version:
            continue
        if a.get('processingState') in ('FAILED', 'INVALID') or a.get('expired'):
            raise ValueError('App Store Connect rejected/expired the uploaded build')
        if a.get('processingState') == 'VALID' and a.get('expired') is False:
            return b['id']
    return None


def digest(root):
    h = hashlib.sha256()
    for f in sorted(root.rglob('*')):
        rel = f.relative_to(root)
        if '.git' in rel.parts:
            continue
        if f.is_symlink():
            raise ValueError('symlinks are not permitted in build exports')
        if f.is_file() and rel.as_posix() != 'ci/request.json':
            h.update(rel.as_posix().encode() + b'\0' + f.read_bytes())
    return h.hexdigest()


def validate(root):
    r = json.loads((root / 'ci/request.json').read_text())
    if r.get('schema') != 1 or r.get('mode') not in ('quick', 'full', 'release') or r.get('linux_checks', 0) <= 0 or r.get('digest') != digest(root):
        raise ValueError('invalid/stale public export request')
    if r['mode'] != 'quick' and r.get('full_gate_results') not in (44, 46, 48):
        raise ValueError('missing complete full gate evidence')
    if 'deferred_timing' in r:
        version = marketing_version(root)
        owner_scope(root, version)
        timing_metadata(r, version)
    return r


if __name__ == '__main__':
    validate(Path(__file__).resolve().parents[1])
    print('Export digest and nonzero Linux check evidence verified')
