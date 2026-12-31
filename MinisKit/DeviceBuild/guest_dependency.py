#!/usr/bin/env python3
"""Resolve the original GuestKit dependency without the retired semver and binary tags."""
import hashlib, os, re, shutil, subprocess, sys, tempfile, tarfile, zipfile
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
REV='36655225094ced8b267d4398f4dcd95cec1d77e0'
REPO='swipt-automation/SwiptermKit'
PIN='7a2cdc97c5646079f64dd9dd97a1150b7deac45a2dfdbfcdece2bb8473b3e859'
ARCHIVES={
 'LibSwipterm':(913263482,'47d99c8a7080e044b9fa5dbd99c23d9add43db06160e36d62e4d166fe1471c72'),
 'LibSwiptermKernel':(913263483,'4a7b71a4e1277d2af143298cf22889bd4263a037f6d25890ddbd966696d6bb48')}

def fetch(url,path,sha):
    if not path.is_file():
        if '--offline' in sys.argv: raise SystemExit('missing dependency: '+path.name)
        part=path.with_suffix('.part')
        subprocess.run(['curl','--proto','=https','--proto-redir','=https','-fsSL','--retry','4','--max-time','350','-H','Accept: application/octet-stream','-o',str(part),url],check=True)
        if hashlib.sha256(part.read_bytes()).hexdigest()!=sha: raise SystemExit('download mismatch: '+path.name)
        os.replace(part,path)
    if hashlib.sha256(path.read_bytes()).hexdigest()!=sha: raise SystemExit('hash mismatch: '+path.name)
    print('Verified',path.name)

def main():
    cache=ROOT/'DeviceBuild/.downloads';cache.mkdir(exist_ok=True)
    v=ROOT/'DeviceBuild/.local';v.mkdir(exist_ok=True)
    src=cache/(REV+'.tar.gz')
    fetch('https://codeload.github.com/'+REPO+'/tar.gz/'+REV,src,PIN)
    with tempfile.TemporaryDirectory(dir=v) as t:
        scratch=Path(t)
        tree=scratch/'SwiptermKit';tree.mkdir()
        with tarfile.open(src,'r:gz') as archive:
            for entry in archive:
                if not entry.isfile(): continue
                rel=Path(*Path(entry.name).parts[1:]);target=tree/rel
                if '..' in rel.parts or rel.is_absolute():raise ValueError(rel)
                target.parent.mkdir(parents=True,exist_ok=True)
                with target.open('xb') as fd:shutil.copyfileobj(archive.extractfile(entry),fd)
        subprocess.run([sys.executable,'Tests/GuestKit/audit.py','--ref',str(tree),'--offline'],cwd=ROOT,check=True)
        package=tree/'Package.swift';text=package.read_text()
        for name,(asset,digest) in ARCHIVES.items():
            path=cache/(name+'.xcframework.zip')
            fetch(f'https://api.github.com/repos/{REPO}/releases/assets/{asset}',path,digest)
            with zipfile.ZipFile(path) as z:
                if z.testzip() or not all(p.startswith(name+'.xcframework/') and '..' not in Path(p).parts for p in z.namelist()):raise ValueError(name)
            if sys.platform=='darwin':subprocess.run(['ditto','-x','-k',str(path),str(tree)],check=True)
            else:
                with zipfile.ZipFile(path) as z:z.extractall(tree)
            if not (tree/(name+'.xcframework')/'Info.plist').is_file():raise ValueError(name)
            pat=r'url: "[^"\n]+/'+name+r'\.xcframework\.zip",\s*checksum: "'+digest+'"'
            text,n=re.subn(pat,f'path: "{name}.xcframework"',text)
            if n!=1:raise ValueError('package mismatch: '+name)
        package.write_text(text)
        dest=v/'SwiptermKit'
        if dest.exists():dest.rename(scratch/'old')
        tree.rename(dest)
        print('Local package ready:',REV)

if __name__=='__main__':main()
