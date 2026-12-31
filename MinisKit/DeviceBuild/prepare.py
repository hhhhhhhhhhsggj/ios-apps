#!/usr/bin/env python3
"""Set up dependencies only. Does not build, sign, install or upload Lumo."""
import argparse, hashlib, json, os, platform, shutil, subprocess, sys, tarfile, tempfile
from pathlib import Path
ROOT=Path(__file__).resolve().parent
PIN='2b184e628505'
APPLE='27B52'
ASSETS={'ios':('toolchainkit-ios-'+PIN+'.tar.zst','2865fb3df242cef630550c517d90d9b0c7cddbe6a09fb0fc498780b0d6696d0e'),
        'clang-headers':('clang-headers-'+PIN+'.tar.zst','cf0a544ad18e51c747fc7a7c926b2ec287d1d64bf8b75bd9461127c01796f5bf')}
SDK_PIN='b59938632a31dd720f5e37b6eac6d8ebb7f46bb93c9f677e45baff52ba51b40d'

def require(ok, msg):
    if not ok: raise SystemExit(msg)

def sha(file):
    d=hashlib.sha256()
    with file.open('rb') as f:
        for part in iter(lambda:f.read(1<<20),b''): d.update(part)
    return d.hexdigest()

def check_sources():
    require(sha(ROOT/'iphoneos-27.2.json')==SDK_PIN,'SDK index changed')
    pins=json.loads((ROOT/'toolchain.json').read_text())
    require(pins['xcodeBuild']==APPLE and pins['tag']=='deps-'+PIN,'unexpected toolchain manifest')
    for name,digest in ASSETS.values():
        require(any(a['name']==name and a['sha256']==digest for a in pins['assets']),'asset pin mismatch')
    sources=json.loads((ROOT/'upstream.json').read_text())
    for name,(_,_,digest) in sources['files'].items():
        require(sha(ROOT/'Sources/Appwright'/name)==digest,'review vendor change: '+name)
    print('Pinned sources, SDK index and toolchain manifest match.')

def get_assets(cache,offline):
    cache.mkdir(parents=True,exist_ok=True)
    for name,digest in ASSETS.values():
        dest=cache/name
        if not dest.exists():
            require(not offline, 'Missing cached download: '+name)
            url='https://github.com/blackpaw-studio/appwright/releases/download/deps-'+PIN+'/'+name
            with tempfile.TemporaryDirectory(dir=cache) as tmp:
                part=Path(tmp)/name
                subprocess.run(['curl','--proto','=https','--proto-redir','=https','-fL','--retry','3','-o',str(part),url],check=True)
                require(sha(part)==digest,'download hash mismatch: '+name); os.replace(part,dest)
        require(sha(dest)==digest,'invalid cache: '+str(dest))
        print('Verified',name)

def extract(archive, out):
    # Only process the fixed, verified assets. No symlinks or hard links.
    with subprocess.Popen(['zstd','-dqfc',str(archive)],stdout=subprocess.PIPE) as proc:
        with tarfile.open(fileobj=proc.stdout,mode='r|') as t:
            for member in t:
                path=Path(member.name)
                require(not path.is_absolute() and '..' not in path.parts,'invalid archive path')
                if member.isdir(): continue
                require(member.isfile() and member.size<500_000_000,'unexpected archive entry')
                target=out/path; target.parent.mkdir(exist_ok=True,parents=True)
                with target.open('xb') as f: shutil.copyfileobj(t.extractfile(member),f,1024*1024)
        proc.stdout.read();require(proc.wait()==0,'decompression failed')

def prepare(cache):
    require(platform.system()=='Darwin','macOS + Xcode 27.2 required to stage host dependencies')
    for exe in ['xcrun','xcodebuild','zstd','lipo','xcodegen']:
        require(shutil.which(exe), 'Missing '+exe)
    def cmd(*args): return subprocess.check_output(args,text=True).strip()
    # The host compiler only consumes ToolchainKit's C module. The embedded
    # swift-frontend and user-imported device SDK still match Xcode 27.2.
    host=cmd('xcodebuild','-version')
    require(any('Build version '+b in host for b in (APPLE,'17F113')), 'Select Xcode 27.2 (27B52) or 26.6 (17F113) for the host')
    with tempfile.TemporaryDirectory(dir=ROOT,prefix='.stage-') as scratch:
        tmp=Path(scratch);new=tmp/'new';new.mkdir()
        for kind,(name,_) in ASSETS.items(): extract(cache/name,tmp/kind)
        xc=new/'ToolchainKit.xcframework'; src=tmp/'ios'
        shutil.copytree(src/'headers',new/'headers')
        subprocess.run(['xcodebuild','-create-xcframework','-library',str(src/'lib/libToolchainKit.a'),'-headers',str(src/'headers'),'-output',str(xc)],check=True)
        clang=new/'ResourceDir/clang';clang.mkdir(parents=True)
        shutil.copytree(tmp/'clang-headers/lib/clang/21/include',clang/'include')
        import llvm_runtime
        raw=llvm_runtime.build(cache,tmp)
        require(raw.read_bytes().startswith(b'!<arch>\n'),'not an arm64 compiler runtime')
        # Store as a deflated resource rather than a raw archive in the host app.
        import zlib
        codec=zlib.compressobj(9,zlib.DEFLATED,-15) # Apple COMPRESSION_ZLIB expects raw deflate
        (new/'ResourceDir/runtime.deflate').write_bytes(codec.compress(raw.read_bytes())+codec.flush())
        (new/'ResourceDir/runtime.sha256').write_text(sha(raw))
        target=ROOT/'.local'
        if target.exists(): target.rename(tmp/'previous')
        try: new.rename(target)
        except Exception:
            if (tmp/'previous').exists(): (tmp/'previous').rename(target)
            raise
    print('Dependencies ready for project-studio.yml; no Lumo build was started.')

if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cache',type=Path,default=ROOT/'.downloads');parser.add_argument('--offline',action='store_true')
    parser.add_argument('--verify-only',action='store_true');parser.add_argument('--sources-only',action='store_true')
    args=parser.parse_args();check_sources()
    if not args.sources_only:
        get_assets(args.cache,args.offline)
        import llvm_runtime
        llvm_runtime.fetch(args.cache,args.offline)
        if not args.verify_only: prepare(args.cache)
