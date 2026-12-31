"""Compare raw bridge loops on *host* pipes, not device or full Linux benchmarks.
Run in MinisKit/: python3 Tests/Alpine/poll_check.py [base LumoLinux.c]
"""
from pathlib import Path
from tempfile import TemporaryDirectory
import sys,subprocess,statistics
source = Path(__file__).resolve().parents[2]/'MinisKit/Alpine/LumoLinux.c'
# Extract the production code; only the guest-specific process-status API is stubbed.
PRELUDE = r'''
#include <unistd.h>
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <errno.h>
#include <stdlib.h>
#include <time.h>
#include <assert.h>
struct siginfo_ {struct {int pid, status;} child;};
static int polls, ready, bytesRead, cancelAt, stopCount, poisoned;
static double now_seconds(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec/1e9; }
static int do_wait(int a,int p,struct siginfo_*s,void*b,int flags) {
    ++polls;
    if(polls>=ready) { s->child.pid=p;s->child.status=7<<8; }
    return 0;
}
static void output(const uint8_t*b,size_t size) { for(int i=0;i<size;i++) assert(b[i]=='z');bytesRead+=size; }
static int interrupted(int j) { return cancelAt && polls>=cancelAt; }
#define SIGKILL_ 9
static void sys_kill(int pid, int sig) { ++stopCount; }
static int check(int waitTicks, int cancel) {
    int out[2],pid=100,job=1,rc=-EIO,timeout_seconds=2;
    double deadline=now_seconds()+timeout_seconds;
    polls=bytesRead=stopCount=0; ready=waitTicks; cancelAt=cancel;
    assert(pipe(out)==0); assert(write(out[1],"zzzz",4)==4); close(out[1]);
'''
END = r'''
    close(out[0]); assert(bytesRead==4); assert(!poisoned); assert(polls==ready);
    if(cancel) assert(stopCount==2 && rc==-ECANCELED); else assert(stopCount==0 && rc==7);
    return 0;
}
int main(void){
    check(3,0); check(3,1);
    for(int i=0;i<35;i++) {
        double start=now_seconds(); check(1,0); printf("%.5f\n",(now_seconds()-start)*1000);
    }
}
'''
with TemporaryDirectory() as directory:
    c = Path(directory)/'poll.c'; bin = Path(directory)/'check'
    for path in [*map(Path,sys.argv[1:]),source]:
        code=path.read_text(); loop=code[code.index('    int stop_code=0'):code.index('    if(!poisoned) {')]
        c.write_text(PRELUDE+loop+END)
        subprocess.run(['cc','-O2','-o',str(bin),str(c)],check=True)
        times=list(map(float,subprocess.check_output([str(bin)]).split()))
        print(path.name, 'host pipe: EOF, delayed exit, cancellation passed;',len(times),'immediate EOFs; median ms',statistics.median(times))
