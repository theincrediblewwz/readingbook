#!/usr/bin/env python3
"""Mount production panels against isolated short/long/empty content."""
from pathlib import Path
import argparse,datetime,hashlib,json,os,plistlib,re,shutil,subprocess
r=Path(__file__).resolve().parents[2];p=argparse.ArgumentParser();p.add_argument('--tag',required=True);p.add_argument('--inspect',action='store_true');p.add_argument('--manual-only',action='store_true');a=p.parse_args();assert a.tag.replace('-','').isalnum()
out=r/'logs/adaptive-panels-20261118'/a.tag;out.mkdir();(out/'tmp').mkdir();(out/'home').mkdir()
b=r/'.build/mac-release/arm64-apple-macosx/release';work=r/'.build/adaptive-panel-sizing-host';work.mkdir(exist_ok=True)
host=Path(__file__).with_name('AdaptivePanelSizingHost.swift')
app=work/'ReadingBook Adaptive Panels.app'
if app.exists():shutil.rmtree(app)
(app/'Contents/MacOS').mkdir(parents=True);(app/'Contents/Resources').mkdir()
objects=[Path(x) for x in (b/'ReadingBook.product/Objects.LinkFileList').read_text().splitlines() if not x.endswith('/ReadingBookLauncher.swift.o')]
env=dict(os.environ,TMPDIR=str(out/'tmp'),CFFIXED_USER_HOME=str(out/'home'))
with (out/'compile.log').open('w') as log:
 c=subprocess.run(['swiftc','-O','-parse-as-library','-enable-testing','-I',str(b/'Modules'),'-module-cache-path',str(r/'.build/shared-module-cache/swift'),'-Xcc','-fmodules-cache-path='+str(r/'.build/shared-module-cache/clang'),str(host),*map(str,objects),'-o',str(app/'Contents/MacOS/AdaptivePanelSizingHost')],env=env,stdout=log,stderr=subprocess.STDOUT)
if c.returncode:print((out/'compile.log').read_text()[-3500:]);raise SystemExit(c.returncode)
shutil.copytree(b/'ReadingBook_ReadingBook.bundle',app/'Contents/Resources/ReadingBook_ReadingBook.bundle')
(app/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier='org.readingbook.adaptive-panels',CFBundleName='ReadingBook Adaptive Panels',CFBundleExecutable='AdaptivePanelSizingHost',CFBundlePackageType='APPL',NSHighResolutionCapable=True)))
subprocess.run(['codesign','--force','--sign','-','--timestamp=none',str(app)],check=True,capture_output=True)
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
inputs={str(x.relative_to(r)):sha(x) for x in [*r.glob('Sources/**/*.swift'),host,Path(__file__).resolve(),*objects]}
(out/'build-manifest.json').write_text(json.dumps(dict(inputsSHA256=inputs,binarySHA256=sha(app/'Contents/MacOS/AdaptivePanelSizingHost')),indent=2)+'\n')
profile='(version 1)(allow default)(deny network-outbound)(deny file-read* (subpath "/Users/wu/Knowledge/ReadingBook"))(deny file-write* (subpath "/Users/wu/Knowledge/ReadingBook"))(deny file-read* (subpath '+json.dumps(str(b/'ReadingBook_ReadingBook.bundle'))+'))'
(out/'sandbox.sb').write_text(profile);start=datetime.datetime.now().strftime('%Y-%m-%d %H:%M:%S')
with (out/'runtime.log').open('w') as log:
 child=subprocess.Popen(['/usr/bin/sandbox-exec','-p',profile,str(app/'Contents/MacOS/AdaptivePanelSizingHost'),str(out)]+(['--inspect'] if a.inspect else [])+(['--manual-only'] if a.manual_only else []),env=env,stdout=log,stderr=subprocess.STDOUT);(out/'pid.txt').write_text(str(child.pid));code=child.wait(timeout=900 if a.inspect or a.manual_only else 180)
with (out/'unified.log').open('w') as log:unified=subprocess.run(['/usr/bin/log','show','--style','compact','--start',start,'--predicate','processIdentifier == '+str(child.pid)],stdout=log,stderr=subprocess.STDOUT,timeout=30)
record=json.loads((out/'result.json').read_text()) if (out/'result.json').exists() else {}
raw=(out/'runtime.log').read_text()+(out/'unified.log').read_text()
warnings={k:raw.count(v) for k,v in [('layout300','300 iterations'),('publishingDuringViewUpdates','Publishing changes from within view updates'),('attributeGraphCycles','AttributeGraph: cycle detected'),('invalidGeometry','Invalid view geometry:')]}
warnings['invalidSwiftUIFrame']=len(re.findall('Invalid frame dimension',raw))
expected=set(re.findall(r'try check\("([^"\n]+)"',host.read_text()))
frozen=all(sha(r/n)==h for n,h in inputs.items())
passed=code==0 and record.get('status')=='passed' and (a.manual_only or set(record.get('checks',{}))==expected) and all(record.get('checks',{}).values()) and (a.manual_only or not any(warnings.values())) and frozen and unified.returncode==0
receipt=dict(mode='manual-fixture' if a.manual_only else 'automated-native',status='passed' if passed else 'failed',checkCount=len(record.get('checks',{})),expectedCheckCount=len(expected),record=record,runtimeWarnings=warnings,sourceAndObjectsFrozen=frozen,realNetworkRequests=0,originalLibraryUsed=False,outboundNetworkDenied=True,exitCode=code)
(out/'report.json').write_text(json.dumps(receipt,ensure_ascii=False,indent=2)+'\n')
print(json.dumps({k:v for k,v in receipt.items() if k!='record'},ensure_ascii=False));print('error',record.get('error',''))
raise SystemExit(0 if passed else 1)
