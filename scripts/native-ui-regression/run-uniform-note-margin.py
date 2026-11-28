#!/usr/bin/env python3
"""Verify uniform note space in the shipped PDFKit reader and a long local book."""
import argparse, datetime, hashlib, json, os, pathlib, plistlib, re, shutil, subprocess, sys
ROOT = pathlib.Path(__file__).resolve().parents[2]
p = argparse.ArgumentParser()
p.add_argument('--bin-dir', type=pathlib.Path, required=True)
p.add_argument('--tag', required=True)
p.add_argument('--book', type=pathlib.Path)
a = p.parse_args()
assert a.tag.replace('-', '').isalnum()
bindir = a.bin_dir.resolve(); assert bindir.is_relative_to(ROOT)
output = ROOT/'logs/map-readiness-notes-20261117'/a.tag
assert not output.exists(), 'Use a fresh tag and preserve prior receipts'
output.mkdir(parents=True); (output/'home').mkdir(); (output/'tmp').mkdir()
work = ROOT/'.build/uniform-note-margin-host'; work.mkdir(exist_ok=True)
source = pathlib.Path(__file__).with_name('UniformNoteMarginHost.swift')
objects = [pathlib.Path(x) for x in (bindir/'ReadingBook.product/Objects.LinkFileList').read_text().splitlines() if not x.endswith('/ReadingBookLauncher.swift.o')]
sha = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
swift_cache = ROOT/'.build/shared-module-cache/swift'; clang_cache = ROOT/'.build/shared-module-cache/clang'
environment = dict(os.environ, TMPDIR=str(output/'tmp'), CFFIXED_USER_HOME=str(output/'home'),
                   SWIFT_MODULECACHE_PATH=str(swift_cache), CLANG_MODULE_CACHE_PATH=str(clang_cache))
binary = work/'UniformNoteMarginHost'
command = ['swiftc', '-parse-as-library', '-enable-testing', '-I', str(bindir/'Modules'), '-module-cache-path', str(swift_cache),
           '-Xcc', '-fmodules-cache-path='+str(clang_cache), str(source), *map(str, objects), '-o', str(binary)]
with (output/'compile.log').open('x') as log:
    built = subprocess.run(command, cwd=ROOT, env=environment, stdout=log, stderr=subprocess.STDOUT)
assert built.returncode == 0, 'Paper-reading host compilation failed'
app = work/'ReadingBook Uniform Notes.app'; contents = app/'Contents'
(contents/'MacOS').mkdir(parents=True, exist_ok=True); (contents/'Resources').mkdir(exist_ok=True)
shutil.copy2(binary, contents/'MacOS/UniformNoteMarginHost')
bundle = contents/'Resources/ReadingBook_ReadingBook.bundle'
if bundle.exists(): shutil.rmtree(bundle)
shutil.copytree(bindir/'ReadingBook_ReadingBook.bundle', bundle)
(contents/'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': 'org.readingbook.uniform-notes', 'CFBundleExecutable': 'UniformNoteMarginHost',
    'CFBundleName': 'ReadingBook Uniform Notes', 'CFBundlePackageType': 'APPL', 'NSHighResolutionCapable': True}))
subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', str(app)], check=True, capture_output=True)
sources = {str(x.relative_to(ROOT)): sha(x) for x in list((ROOT/'Sources').rglob('*.swift')) + [source, pathlib.Path(__file__).resolve()]}
(output/'build-manifest.json').write_text(json.dumps({'sourceSHA256': sources, 'binarySHA256': sha(binary),
    'objectSHA256': {str(x.relative_to(ROOT)): sha(x) for x in objects}}, indent=2))
started = datetime.datetime.now().strftime('%Y-%m-%d %H:%M:%S')
# A hand-packed app must work without SwiftPM's development resource fallback.
# Keep the real bundle in Contents/Resources, while denying only the separate
# build-tree copy. This catches runtime Bundle.module calls that otherwise pass
# in Debug/CI and trap only after installation on another computer.
assert not (app/'ReadingBook_ReadingBook.bundle').exists()
blocked_bundle = bindir/'ReadingBook_ReadingBook.bundle'
profile = '(version 1) (allow default) (deny network-outbound) (deny file-read* (subpath "/Users/wu/Knowledge/ReadingBook")) (deny file-write* (subpath "/Users/wu/Knowledge/ReadingBook")) (deny file-read* (subpath ' + json.dumps(str(blocked_bundle)) + '))'
(output/'resource-sandbox.sb').write_text(profile+'\n')
assert pathlib.Path('/usr/bin/sandbox-exec').is_file(), 'macOS resource-isolation verifier unavailable'
runtime_command = ['/usr/bin/sandbox-exec', '-p', profile, str(contents/'MacOS/UniformNoteMarginHost'), str(output)]
if a.book:
    book = a.book.resolve(); assert book.is_relative_to(ROOT) and book.is_file()
    runtime_command.append(str(book))
with (output/'runtime.log').open('x') as log:
    child = subprocess.Popen(runtime_command, cwd=ROOT, env=environment, stdout=log, stderr=subprocess.STDOUT)
    try: status = child.wait(timeout=120)
    except subprocess.TimeoutExpired:
        subprocess.run(['sample', str(child.pid), '3', '-file', str(output/'timeout.sample.txt')], capture_output=True, timeout=10)
        child.kill(); status = child.wait()
logs = subprocess.run(['/usr/bin/log', 'show', '--style', 'compact', '--start', started, '--predicate', 'processIdentifier == '+str(child.pid)], capture_output=True, text=True, timeout=30)
runtime = logs.stdout + logs.stderr; (output/'unified.log').write_text(runtime)
runtime += (output/'runtime.log').read_text()
warnings = {key: runtime.count(pattern) for key, pattern in [('layout300', '300 iterations'), ('publishingDuringViewUpdates', 'Publishing changes from within view updates'), ('attributeGraphCycles', 'AttributeGraph: cycle detected')]}
warnings['invalidViewGeometry'] = len(re.findall(r'invalid (?:frame|view) (?:dimension|geometry)', runtime, re.I))
record = json.loads((output/'result.json').read_text()) if (output/'result.json').exists() else {}
frozen = all(sha(ROOT/n) == h for n,h in sources.items())
passed = status == 0 and logs.returncode == 0 and not any(warnings.values()) and record.get('status') == 'passed' and frozen and all(record.get('checks', {}).values())
report = {'probe': 'uniform-note-margin', 'status': 'passed' if passed else 'failed', 'passed': passed, 'exitCode': status,
    'unifiedLogReturncode': logs.returncode, 'runtimeWarnings': warnings, 'sourceStillFrozen': frozen, 'hostSourceSHA256': sha(source), 'checkCount': len(record.get('checks', {})), 'record': record, 'realNetworkRequests': 0, 'outboundNetworkDenied': True}
report.update(buildResourceFallbackDenied=True, blockedBuildResourceBundle=str(blocked_bundle),
    sandboxProfileSHA256=sha(output/'resource-sandbox.sb'), actualAppResourceBundle=str(bundle))
(output/'report.json').write_text(json.dumps(report, indent=2)+'\n')
print(json.dumps(report)); sys.exit(0 if passed else 1)
