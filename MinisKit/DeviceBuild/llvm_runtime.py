"""Rebuild selected open compiler-rt builtins instead of redistributing Xcode's compiler archive."""
from pathlib import Path
import hashlib, re, subprocess, tarfile, shutil

VERSION='21.1.8'
PIN='dd54ae21aee1780fac59445b51ebff601ad016b31ac3a7de3b21126fd3ccb229'
NAME=f'compiler-rt-{VERSION}.src.tar.xz'
URL=f'https://github.com/llvm/llvm-project/releases/download/llvmorg-{VERSION}/{NAME}'

def fetch(cache, offline):
    path=cache/NAME
    if not path.exists():
        if offline: raise SystemExit('Missing '+NAME)
        subprocess.run(['curl','--proto','=https','--proto-redir','=https','-fsSL','--retry','3',URL,'-o',str(path)],check=True)
    if hashlib.sha256(path.read_bytes()).hexdigest()!=PIN: raise SystemExit('LLVM runtime source checksum mismatch')
    print('Verified',NAME)
    return path

def sources(path, tmp):
    base=tmp/'builtins';base.mkdir()
    with tarfile.open(path,'r:xz') as archive:
        for entry in archive:
            if not entry.isfile() or '/lib/builtins/' not in entry.name:continue
            rel=Path(entry.name.split('/lib/builtins/',1)[1]);
            if '..' in rel.parts or rel.is_absolute(): raise ValueError(rel)
            out=base/rel;out.parent.mkdir(parents=True,exist_ok=True)
            with out.open('xb') as dest: shutil.copyfileobj(archive.extractfile(entry),dest)
    text=(base/'CMakeLists.txt').read_text()
    generic=text.split('set(GENERIC_SOURCES\n',1)[1].split(')',1)[0]
    files=[x for x in generic.split() if re.fullmatch('[a-z0-9_]+[.]c',x) and x not in ('trampoline_setup.c','fp_mode.c','apple_versioning.c')]+['aarch64/fp_mode.c']
    if 'os_version_check.c' not in files or len(files)<95 or not all((base/f).is_file() for f in files): raise SystemExit('LLVM builtins source list mismatch')
    return base,files

def build(cache,tmp):
    base,files=sources(cache/NAME,tmp)
    sdk=subprocess.check_output(['xcrun','--sdk','iphoneos','--show-sdk-path'],text=True).strip()
    subprocess.run(['xcrun','--sdk','iphoneos','clang','-c','-target','arm64-apple-ios17.0','-isysroot',sdk,'-fvisibility=hidden','-fno-builtin','-fno-stack-protector','-fblocks','-Os','-std=gnu11','-include','stdbool.h','-I',str(base),*[str(base/f) for f in files]],cwd=tmp,check=True)
    objects=[Path(f).stem+'.o' for f in files]
    raw=tmp/'runtime.a'
    subprocess.run(['xcrun','libtool','-static','-no_warning_for_no_symbols','-o',str(raw),*objects],cwd=tmp,check=True)
    return raw
