#include "../../MinisKit/Alpine/LumoLinux.h"
#include <stdio.h>
#include <errno.h>
#include <stdlib.h>
#include <pthread.h>
#include <string.h>
#include <unistd.h>
#include <stdint.h>

static char transcript[32768];
static size_t used;
static void check(int value, const char *why) {
    if (!value) { fprintf(stderr, "HOST CHECK FAILED: %s\n",why); exit(2); }
}
static int run(uint64_t id, const char *command, int interactive, unsigned timeout) {
    used=0; transcript[0]=0;
    int rc = lumo_linux_run(id,command,interactive,timeout,^(const uint8_t *bytes,size_t n){
        if(n > sizeof(transcript)-used-1) n=sizeof(transcript)-used-1;
        memcpy(transcript+used,bytes,n); used+=n; transcript[used]=0;
    });
    fprintf(stderr,"CHECK %llu status %d: %.500s\n",(unsigned long long)id,rc,transcript);
    return rc;
}
static void *send_input(void *unused) {
    const uint8_t data[]="from-host\n";
    for(int i=0;i<200;i++) {
        if(lumo_linux_write(3,data,sizeof(data)-1)==sizeof(data)-1) break;
        usleep(30000);
    }
    return NULL;
}
static void *cancel_job(void *unused) {
    usleep(750000); lumo_linux_cancel(4); return NULL;
}
int main(int argc,char **argv) {
    check(argc==3,"expected isolated rootfs and exchange folder");
    char path[4096];snprintf(path,sizeof(path),"%s/probe.txt",argv[2]);
    FILE *f=fopen(path,"wx"); check(f!=NULL,"make exchange probe"); fputs("Lumo\n",f);fclose(f);
    int rc=lumo_linux_boot(argv[1],argv[2]);fprintf(stderr,"boot=%d\n",rc);check(rc==0,"mount/init");
    check(run(1,"set -e; uname -m; cat /etc/alpine-release; apk --version; cd /work; cat probe.txt | tr a-z A-Z > result.txt; cat result.txt; echo test-error >&2",0,45)==0,"BusyBox shell");
    check(strstr(transcript,"aarch64") && strstr(transcript,"3.21.3") && strstr(transcript,"LUMO") && strstr(transcript,"test-error"),"architecture, OS, pipe, stderr");
    snprintf(path,sizeof(path),"%s/result.txt",argv[2]);f=fopen(path,"r");char result[24];check(f && fgets(result,sizeof(result),f) && !strcmp(result,"LUMO\n"),"guest to host");fclose(f);
    check(run(2,"exit 17",0,10)==17,"nonzero exit code");
    pthread_t tid;check(!pthread_create(&tid,NULL,send_input,NULL),"stdin helper");
    rc=run(3,"read line; echo got:$line",1,10);pthread_join(tid,NULL);
    check(rc==0 && strstr(transcript,"got:from-host"),"interactive input");
    check(!pthread_create(&tid,NULL,cancel_job,NULL),"cancel helper");
    rc=run(4,"echo start; sleep 40",0,12);pthread_join(tid,NULL);
    check(rc==-ECANCELED,"cancel");
    check(run(5,"sleep 12",0,1)==-ETIMEDOUT,"timeout");
    check(run(6,"echo still-alive",0,15)==0 && strstr(transcript,"still-alive"),"recovery after interruption");
    fprintf(stderr,"LUMO_ALPINE_HOST_PASS\n"); return 0;
}
