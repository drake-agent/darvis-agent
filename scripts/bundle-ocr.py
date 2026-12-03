"""Bundle the installed arm64 Tesseract runtime without changing the host installation.

Usage: bundle-ocr.py <new OCR folder> | bundle-ocr.py --which
Tesseract comes from DARVIS_TESSERACT (an executable, no fallback when set), else /opt/homebrew/bin/tesseract, else the
user-prefix Homebrew that scripts/setup-studio-tesseract.sh installs. Everything else (dependencies, licenses, model)
is read from the Homebrew prefix that binary lives in, and no path of that prefix is left in the bundle.
"""
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import sys

CANDIDATES = (pathlib.Path('/opt/homebrew/bin/tesseract'), pathlib.Path.home() / '.local/darvis-homebrew/bin/tesseract')


def find_tesseract(environ, candidates=CANDIDATES):
    if 'DARVIS_TESSERACT' in environ:
        value = environ['DARVIS_TESSERACT']
        path = pathlib.Path(value)
        if not value or not path.is_file() or not os.access(path, os.X_OK):
            raise SystemExit('bundle-ocr: DARVIS_TESSERACT=%r is not an executable tesseract file' % value)
        return path
    for path in candidates:
        if path.is_file() and os.access(path, os.X_OK):
            return path
    raise SystemExit('bundle-ocr: no tesseract at %s; on the Studio run bash scripts/setup-studio-tesseract.sh'
                     % ' or '.join(str(path) for path in candidates))


def homebrew_prefix(binary):
    """The folder above `Cellar` in the binary's real path: /opt/homebrew for a standard Homebrew."""
    parts = binary.resolve().parts
    if 'Cellar' not in parts:
        raise SystemExit('bundle-ocr: %s is not inside a Homebrew Cellar (<prefix>/Cellar/tesseract/<version>)' % binary)
    return pathlib.Path(*parts[:len(parts) - 1 - parts[::-1].index('Cellar')])


def keg(path, prefix):
    """<prefix>/Cellar/<package>/<version> holding path."""
    cellar = prefix / 'Cellar'
    package, version = path.relative_to(cellar).parts[:2]
    return cellar / package / version


def bundle(target, binary):
    prefix = homebrew_prefix(binary)
    inside = str(prefix) + '/'
    source = binary.resolve()
    pending, seen, dependencies = [source], set(), {}
    while pending:
        path = pending.pop().resolve()
        if path in seen:
            continue
        seen.add(path)
        lines = subprocess.check_output(['otool', '-L', str(path)], text=True).splitlines()[1:]
        dependencies[path] = []
        for line in lines:
            dependency = line.strip().split(' (')[0]
            if dependency.startswith(inside):
                dependencies[path].append((dependency, pathlib.Path(dependency).resolve()))
                pending.append(pathlib.Path(dependency))
            elif dependency.startswith(('@rpath/', '@loader_path/')):
                resolved = (path.parent / dependency.split('/', 1)[1]).resolve()
                assert resolved.is_file(), 'Unresolved local runtime path: ' + dependency
                dependencies[path].append((dependency, resolved))
                pending.append(resolved)
            else:
                assert dependency.startswith(('/usr/lib/', '/System/Library/')), dependency

    destinations = {path: target / ('bin' if path == source else 'lib') / path.name for path in seen}
    assert len(set(destinations.values())) == len(destinations)
    manifest = []
    for path, destination in destinations.items():
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, destination)
        destination.chmod(0o755)
        if path != source:
            subprocess.run(['install_name_tool', '-id', '@loader_path/' + path.name, str(destination)], check=True)
        for old, dependency in dependencies[path]:
            relative = '@loader_path/' + ('../lib/' if path == source else '') + dependency.name
            subprocess.run(['install_name_tool', '-change', old, relative, str(destination)], check=True)
        subprocess.run(['codesign', '--force', '--sign', '-', str(destination)], check=True, capture_output=True)
        package = keg(path, prefix)
        notices = [item for item in package.iterdir() if item.is_file() and any(word in item.name.upper() for word in ['LICENSE', 'COPYING', 'COPYRIGHT', 'NOTICE'])]
        if package.parent.name == 'leptonica':
            notices.append(package / 'include/leptonica/allheaders.h')
        assert notices, 'Missing license: ' + str(package)
        license_dir = target / 'licenses' / package.parent.name
        license_dir.mkdir(parents=True, exist_ok=True)
        for notice in notices:
            shutil.copy2(notice, license_dir / notice.name)
        manifest.append(dict(package=package.parent.name, version=package.name, file=str(destination.relative_to(target)), source_sha256=hashlib.sha256(path.read_bytes()).hexdigest()))

    models = target / 'tessdata'
    models.mkdir()
    model = source.parent.parent / 'share/tessdata/eng.traineddata'
    shutil.copy2(model, models / model.name)
    manifest.append(dict(package='tesseract-eng-model', file='tessdata/eng.traineddata', source_sha256=hashlib.sha256(model.read_bytes()).hexdigest()))
    (target / 'manifest.json').write_text(json.dumps(manifest, indent=2))
    for destination in destinations.values():
        assert inside not in subprocess.check_output(['otool', '-L', str(destination)], text=True)
    print(json.dumps(dict(files=len(destinations), model_bytes=model.stat().st_size, destination=str(target))))


def main(argv, environ):
    if argv[1:] == ["--which"]:
        binary = find_tesseract(environ)
        print('tesseract %s (prefix %s)' % (binary, homebrew_prefix(binary)))
        return
    target = pathlib.Path(argv[1]).resolve()
    assert not target.exists(), 'OCR bundle already exists'
    bundle(target, find_tesseract(environ))


if __name__ == '__main__':
    main(sys.argv, os.environ)
