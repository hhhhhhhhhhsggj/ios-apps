"""Ad hoc only. Sign nested code first, verify and print the bundle versions."""
import plistlib, subprocess, sys
from pathlib import Path
app=Path(sys.argv[1]).resolve(strict=True)
if app.suffix != '.app' or app.parent.name != 'Payload':raise ValueError('expected Payload/*.app')
def order(p):return -len(p.parts),p.as_posix()
code=[p for p in app.rglob('*') if not p.is_symlink() and ((p.is_dir() and p.suffix in ('.framework','.app','.appex')) or (p.is_file() and p.suffix=='.dylib'))]
for p in [*sorted(code,key=order),app]:
    if p.suffix in ('.appex','.app'):
        info=plistlib.loads((p/'Info.plist').read_bytes()); v=info['CFBundleShortVersionString'];b=info['CFBundleVersion']
        if (v,b)!=('1.8.0','16'):raise ValueError((p.name,v,b))
        print('Version:',p.name,v,b)
    subprocess.run(['codesign','--force','--sign','-','--timestamp=none',str(p)],check=True)
    subprocess.run(['codesign','--verify','--strict',str(p)],check=True)
