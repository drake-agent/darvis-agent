#!/usr/bin/env python3
"""Checks for the iPhone TestFlight lane (scripts/testflight-ios.sh), before any upload.

    python3 scripts/ios-ipa-evidence.py build/testflight-ios/<build>/Darvis.xcarchive --build N [--unsigned]
    python3 scripts/ios-ipa-evidence.py build/testflight-ios/<build>/export/Darvis.ipa --build N

Both read the built bundles' own Info.plists: app and widget CFBundleShortVersionString = 1.0 (--version), both
CFBundleVersion = N, bundle ids app.darvis.phone / app.darvis.phone.widgets. A signed archive also has
every Mach-O signed by the team (verify-ios-signatures.py). An IPA additionally gets JSON evidence: sha256 and size,
signing authority, embedded profile kind, and the entitlements TestFlight needs (get-task-allow false, aps-environment
production), and the same distribution authority, app-store profile kind (an all-devices profile is `enterprise`) and
get-task-allow checks for the widget appex. Every failure prints a line starting `ARCHIVE CHECK FAILED:` on stderr; exit 0 only when every check
passes. Reads only; uploads nothing.
"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location('verify_ios_signatures', HERE / 'verify-ios-signatures.py')
verify_ios_signatures = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(verify_ios_signatures)


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest()


def signing(app):
    info = subprocess.run(['codesign', '-d', '--verbose=2', str(app)], capture_output=True, text=True).stderr
    fields = {}
    for line in info.splitlines():
        key, _, value = line.partition('=')
        if key in ('Authority', 'TeamIdentifier', 'Identifier') and key not in fields:
            fields[key] = value
    return fields


def entitlements(app):
    out = subprocess.run(['codesign', '-d', '--entitlements', '-', '--xml', str(app)], capture_output=True)
    return plistlib.loads(out.stdout) if out.stdout.strip() else {}


def profile(app):
    path = app / 'embedded.mobileprovision'
    if not path.exists():
        return {}
    decoded = subprocess.run(['security', 'cms', '-D', '-i', str(path)], capture_output=True).stdout
    data = plistlib.loads(decoded)
    ents = data.get('Entitlements', {})
    if ents.get('get-task-allow'):
        kind = 'development'
    elif data.get('ProvisionsAllDevices'):
        kind = 'enterprise'
    elif data.get('ProvisionedDevices'):
        kind = 'ad-hoc'
    else:
        kind = 'app-store'
    return {'name': data.get('Name'), 'team': (data.get('TeamIdentifier') or [None])[0], 'kind': kind,
            'expires': data.get('ExpirationDate').isoformat() if data.get('ExpirationDate') else None}


VERSION = '1.0'
WIDGET_ID = 'app.darvis.phone.widgets'


def read_plist(path):
    try:
        with path.open('rb') as stream:
            return plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException) as error:
        return {'_error': str(error)}


def version_errors(app, bundle_id, version, build):
    """App and its widget: the versions and ids the archive really carries, not the project settings."""
    errors = []
    widgets = sorted((app / 'PlugIns').glob('*.appex'))
    if len(widgets) != 1:
        return ['expected one widget in %s/PlugIns, found %d' % (app.name, len(widgets))]
    for name, bundle, want_id in (('app', app, bundle_id), ('widget', widgets[0], WIDGET_ID)):
        info = read_plist(bundle / 'Info.plist')
        if '_error' in info:
            errors.append('%s Info.plist unreadable: %s' % (name, info['_error']))
            continue
        if info.get('CFBundleIdentifier') != want_id:
            errors.append('%s bundle id %r, expected %r' % (name, info.get('CFBundleIdentifier'), want_id))
        if info.get('CFBundleShortVersionString') != version:
            errors.append('%s version %r, expected %r' % (name, info.get('CFBundleShortVersionString'), version))
        if str(info.get('CFBundleVersion')) != str(build):
            errors.append('%s build %r, expected %r' % (name, info.get('CFBundleVersion'), str(build)))
    return errors


def archive_check(archive, team, bundle_id, version, build, unsigned):
    apps = sorted((archive / 'Products' / 'Applications').glob('*.app'))
    if len(apps) != 1:
        return {'archive': str(archive), 'passed': False,
                'errors': ['expected one Products/Applications/*.app, found %d' % len(apps)]}
    errors = version_errors(apps[0], bundle_id, version, build)
    if not unsigned:
        deep = verify_ios_signatures.verify(apps[0], team)
        errors += ['%s: %s' % (item['path'], item['reason']) for item in deep['errors']]
    return {'archive': str(archive), 'version': version, 'build': str(build), 'signed': not unsigned,
            'passed': not errors, 'errors': errors}


def distribution_errors(prefix, record):
    """App Store distribution signing for one bundle's signing, profile and entitlements record."""
    errors = []
    authority = record['signing'].get('Authority') or ''
    if not authority.startswith(('Apple Distribution', 'iPhone Distribution')):
        errors.append('%ssigned by %r, not a distribution certificate' % (prefix, record['signing'].get('Authority')))
    if record['profile'].get('kind') != 'app-store':
        errors.append('%sembedded profile kind %r, expected app-store' % (prefix, record['profile'].get('kind')))
    if record['entitlements'].get('get-task-allow'):
        errors.append('%sget-task-allow is true (development build)' % prefix)
    return errors


def evidence(ipa, team, bundle_id, version=VERSION, build=None):
    result = {'ipa': str(ipa), 'ipa_sha256': sha256(ipa), 'ipa_bytes': ipa.stat().st_size}
    errors = []
    with tempfile.TemporaryDirectory() as scratch:
        subprocess.run(['ditto', '-x', '-k', str(ipa), scratch], check=True)
        apps = sorted(Path(scratch, 'Payload').glob('*.app'))
        if len(apps) != 1:
            return {**result, 'passed': False, 'errors': ['expected one Payload/*.app, found %d' % len(apps)]}
        app = apps[0]
        with (app / 'Info.plist').open('rb') as stream:
            info = plistlib.load(stream)
        result.update(bundle_id=info.get('CFBundleIdentifier'), version=info.get('CFBundleShortVersionString'),
                      build=info.get('CFBundleVersion'))
        result['signing'] = signing(app)
        result['profile'] = profile(app)
        ents = entitlements(app)
        result['entitlements'] = {key: ents.get(key) for key in
                                  ('application-identifier', 'com.apple.developer.team-identifier',
                                   'aps-environment', 'get-task-allow', 'beta-reports-active')}
        widgets = sorted((app / 'PlugIns').glob('*.appex'))
        result['widget'] = None
        if len(widgets) == 1:
            widget_ents = entitlements(widgets[0])
            result['widget'] = {'signing': signing(widgets[0]), 'profile': profile(widgets[0]),
                                'entitlements': {key: widget_ents.get(key) for key in
                                                 ('application-identifier', 'com.apple.developer.team-identifier',
                                                  'get-task-allow', 'beta-reports-active')}}
        errors += version_errors(app, bundle_id, version, build if build is not None else result['build'])
        deep = verify_ios_signatures.verify(app, team)
        result['binaries'] = deep['binaries']
        errors += ['%s: %s' % (item['path'], item['reason']) for item in deep['errors']]
    if result['bundle_id'] != bundle_id:
        errors.append('bundle id %r, expected %r' % (result['bundle_id'], bundle_id))
    if result['signing'].get('TeamIdentifier') != team:
        errors.append('signing team %r, expected %r' % (result['signing'].get('TeamIdentifier'), team))
    errors += distribution_errors('', result)
    if result['widget'] is not None:
        errors += distribution_errors('widget ', result['widget'])
    if result['entitlements']['aps-environment'] != 'production':
        errors.append('aps-environment %r, expected production' % result['entitlements']['aps-environment'])
    return {**result, 'passed': not errors, 'errors': errors}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('path', type=Path, help='a .xcarchive or an exported .ipa')
    parser.add_argument('--team', default='TEAMID0000')
    parser.add_argument('--bundle-id', default='app.darvis.phone')
    parser.add_argument('--version', default=VERSION)
    parser.add_argument('--build', required=True)
    parser.add_argument('--unsigned', action='store_true', help='archive only: skip the signature checks')
    args = parser.parse_args()
    path = args.path.resolve()
    if path.suffix == '.xcarchive':
        report = archive_check(path, args.team, args.bundle_id, args.version, args.build, args.unsigned)
    else:
        report = evidence(path, args.team, args.bundle_id, args.version, args.build)
    print(json.dumps(report, indent=2, default=str))
    for error in report['errors']:
        print('ARCHIVE CHECK FAILED: %s' % error, file=sys.stderr)
    sys.exit(0 if report['passed'] else 1)
