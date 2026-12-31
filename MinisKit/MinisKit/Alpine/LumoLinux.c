// Lumo experiment. The combined iSH target is distributed under GPL-3.0.
#define ISH_INTERNAL 1
#define GUEST_ARM64 1
#define ENGINE_ASBESTOS 1
#define LOG_HANDLER_NSLOG 1
#define ISH_JIT 1
#define ISH_JIT_NO_EMIT 1
#include "LumoLinux.h"
#include <pthread.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/stat.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "kernel/init.h"
#include "kernel/calls.h"
#include "fs/fake.h"
#include "fs/devices.h"
#include "fs/real.h"
#include "fs/path.h"

// Public in kernel/exit.c in the pinned fork, not exported by calls.h.
extern int do_wait(int, pid_t_, struct siginfo_ *, struct rusage_ *, int);
static struct task *init_task;
static pthread_mutex_t serial = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t control = PTHREAD_MUTEX_INITIALIZER;
static int input = -1, poisoned = 0;
static uint64_t running, cancelled;
static double now_seconds(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC,&ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}
static void close_host(int *fd) { if (*fd >= 0) close(*fd); *fd = -1; }
static void memory_node(const char *name, int minor_number) {
    generic_mknodat(AT_PWD, name, S_IFCHR | 0666, dev_make(MEM_MAJOR, minor_number));
}
int lumo_linux_boot(const char *data, const char *exchange) {
    if (pthread_mutex_trylock(&serial)) return -EBUSY;
    struct task *prior = current;
    int rc = -EIO;
    if (poisoned) goto end;
    if (init_task) { rc = 0; goto end; }
    char root[4096], shared[4096];
    if (!realpath(data,root) || !realpath(exchange,shared)) { rc = -ENOENT; goto end; }
    poisoned = 1;
    ish_set_anon_page_limit(16384);
    rc = mount_root(&fakefs, root);
    if (rc < 0) goto end;
    fakefs_set_rootfs_data_path(root);
    rc = become_first_process();
    if (rc < 0 || !current) { rc = -EIO; goto end; }
    current->thread = pthread_self();
    generic_mkdirat(AT_PWD, "/dev",0755);
    generic_mkdirat(AT_PWD, "/dev/pts",0755);
    generic_mkdirat(AT_PWD, "/dev/shm",01777);
    generic_mkdirat(AT_PWD, "/proc",0555);
    memory_node("/dev/null",DEV_NULL_MINOR);
    memory_node("/dev/zero",DEV_ZERO_MINOR);
    memory_node("/dev/full",DEV_FULL_MINOR);
    memory_node("/dev/random",DEV_RANDOM_MINOR);
    memory_node("/dev/urandom",DEV_URANDOM_MINOR);
    rc = do_mount(&procfs,"proc","/proc","",0);
    if (rc < 0) goto end;
    rc = do_mount(&devptsfs,"devpts","/dev/pts","",0);
    if (rc < 0) goto end;
    // Only expose a dedicated exchange directory, never Documents or app credentials.
    rc = fakefs_bind_mount("/work",shared,false);
    if (rc < 0) goto end;
    init_task = current;
    poisoned = 0;
    rc = 0;
end:
    current = prior;
    pthread_mutex_unlock(&serial);
    return rc;
}

int lumo_linux_write(uint64_t job, const uint8_t *bytes, size_t length) {
    pthread_mutex_lock(&control);
    int n = -EPIPE;
    if (running == job && input >= 0 && length && length <= 4096) {
        ssize_t result = write(input,bytes,length);
        n = result < 0 ? -errno : (int)result;
    }
    pthread_mutex_unlock(&control);
    return n;
}
void lumo_linux_cancel(uint64_t job) {
    pthread_mutex_lock(&control); cancelled = job; pthread_mutex_unlock(&control);
}
static int interrupted(uint64_t job) {
    pthread_mutex_lock(&control); int stop = cancelled == job; pthread_mutex_unlock(&control); return stop;
}
static int bridge_fd(int guest, int host) {
    int fd = dup(host);
    if (fd < 0) return -errno;
    struct fd *wrapper = adhoc_fd_create(&realfs_fdops);
    if (!wrapper || IS_ERR(wrapper)) { close(fd); return -ENOMEM; }
    wrapper->real_fd = fd;
    current->files->files[guest] = wrapper;
    return 0;
}

int lumo_linux_run(uint64_t job, const char *command, int interactive,
                   unsigned timeout_seconds, void (^output)(const uint8_t *, size_t)) {
    if (!job || strlen(command)>32768) return -EINVAL;
    if (pthread_mutex_trylock(&serial)) return -EBUSY;
    int rc = -EIO, in[2] = {-1,-1}, out[2] = {-1,-1};
    struct task *prior = current;
    char *args = NULL;
    if (!init_task || poisoned) goto done;
    if (interrupted(job)) { rc = -ECANCELED; goto done; }
    if (pipe(in) || pipe(out)) { rc = -errno; goto done; }
#ifdef F_SETNOSIGPIPE
    // An interactive child can close stdin concurrently with a terminal keystroke.
    if (interactive && fcntl(in[1], F_SETNOSIGPIPE, 1) == -1) { rc = -errno; goto done; }
#endif
    if (fcntl(in[1],F_SETFL,O_NONBLOCK)<0 || fcntl(out[0],F_SETFL,O_NONBLOCK)<0) goto done;
    // iSH exec ABI uses flattened, double-NUL terminated argv/envp.
    const char env[] = "PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin\0HOME=/root\0TERM=dumb\0LANG=C.UTF-8\0PS1=alpine$ \0";
    const char prefix[] = "/bin/sh\0-c\0";
    args = calloc(1, sizeof(prefix) + strlen(command) + 2);
    if (!args) goto done;
    memcpy(args,prefix,sizeof(prefix)-1);
    memcpy(args+sizeof(prefix)-1,command,strlen(command));
    current = init_task;
    init_task->thread = pthread_self();
    rc = become_new_init_child();
    if (rc < 0) goto done;
    struct task *child = current;
    int pid = child->pid;
    if ((rc=bridge_fd(0,in[0]))<0 || (rc=bridge_fd(1,out[1]))<0 || (rc=bridge_fd(2,out[1]))<0) goto failed_child;
    close_host(&in[0]); close_host(&out[1]);
    if (!interactive) close_host(&in[1]);
    rc = do_execve("/bin/sh",3,args,env);
    if (rc < 0) goto failed_child;
    current = init_task;
    rc = task_start(child);
    if (rc < 0) goto failed_child;
    pthread_mutex_lock(&control); running=job; input=in[1]; pthread_mutex_unlock(&control);
    double deadline = now_seconds() + timeout_seconds;
    int stop_code=0, eof=0;
    int idle_ms=4, eof_delay_us=500;
    for (;;) {
        // Probe briefly after launch/output, back off on long silent jobs. EOF
        // must not add a mandatory sleep before we check for an exited child.
        struct pollfd p = { .fd=out[0], .events=POLLIN };
        if (!eof && poll(&p,1,idle_ms)>0) {
            idle_ms=4;
            uint8_t bytes[8192];
            for(int j=0; j<8; ++j) {
                ssize_t n=read(out[0],bytes,sizeof(bytes));
                if(n==0) { eof=1; break; }
                if(n<0) break;
                output(bytes,(size_t)n);
            }
        } else if (!eof) {
            idle_ms = idle_ms < 20 ? idle_ms * 2 : 40;
        }
        struct siginfo_ info = {0};
        // P_PID=1, WEXITED|WNOHANG=5 in this pinned kernel.
        int w = do_wait(1,pid,&info,NULL,5);
        if(w<0 || info.child.pid == pid) {
            int status=info.child.status;
            rc = w<0 ? w : ((status & 127) ? 128+(status & 127) : ((status>>8)&255));
            if(stop_code) rc=stop_code;
            for(int j=0; j<32; j++) {
                uint8_t bytes[4096]; ssize_t n=read(out[0],bytes,sizeof(bytes));
                if(n<=0) break; output(bytes,(size_t)n);
            }
            break;
        }
        if (!stop_code && (interrupted(job) || (timeout_seconds && now_seconds()>=deadline))) {
            stop_code=interrupted(job) ? -ECANCELED : -ETIMEDOUT;
            if (pid>1) { sys_kill(-pid,SIGKILL_); sys_kill(pid,SIGKILL_); }
            deadline=now_seconds()+3;
        } else if(stop_code && now_seconds()>=deadline) { rc=stop_code; poisoned=1; break; }
        // Job closed stdout before exiting. Do not spin on a permanently ready HUP.
        if(eof) {
            usleep((useconds_t)eof_delay_us);
            if(eof_delay_us < 16000) eof_delay_us *= 2;
        }
    }
    if(!poisoned) {
        for(int j=0;j<256;j++) {
            struct siginfo_ orphan={0};
            if(do_wait(0,0,&orphan,NULL,5)<0 || !orphan.child.pid) break;
        }
    }
    goto done;
failed_child:
    // Never run do_exit on a host dispatch queue: it calls pthread_exit.
    // An incomplete guest cannot be reused. Release its pipe references and refuse relaunch.
    poisoned = 1;
    for(int j=0;j<3;j++) {
        struct fd *f=child->files->files[j];
        if(f) { child->files->files[j]=NULL; fd_close(f); }
    }
done:
    pthread_mutex_lock(&control); running=0; input=-1; pthread_mutex_unlock(&control);
    current = prior;
    close_host(&out[0]); close_host(&out[1]); close_host(&in[0]); close_host(&in[1]);
    free(args);
    pthread_mutex_unlock(&serial);
    return rc;
}
