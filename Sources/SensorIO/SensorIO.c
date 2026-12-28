#include "unzip.h"
#include "SensorIO.h"
#include <math.h>
#include <string.h>
#include <errno.h>

typedef struct { unzFile zip; int first; } Cursor;
void *ng_open(const char *path) {
    unzFile file = unzOpen64(path);
    if (!file) return NULL;
    Cursor *c = calloc(1,sizeof(Cursor));
    if (!c) { unzClose(file); return NULL; }
    c->zip = file; c->first = 1;
    return c;
}
int ng_next(void *handle, char *name, int length) {
    Cursor *c = handle;
    int rc = c->first ? unzGoToFirstFile(c->zip) : unzGoToNextFile(c->zip);
    c->first = 0;
    if (rc == UNZ_END_OF_LIST_OF_FILE) return 0;
    unz_file_info64 info;
    if (rc || unzGetCurrentFileInfo64(c->zip,&info,name,length,NULL,0,NULL,0)
        || info.size_filename >= length) return -1;
    name[info.size_filename] = 0;
    return 1;
}
int ng_copy(void *handle, const char *path, uint64_t limit) {
    unzFile z = ((Cursor *)handle)->zip;
    if (unzOpenCurrentFile(z)) return -1;
    FILE *out = fopen(path,"wb");
    int rc = -1;
    if (out) {
        char buf[65536]; int n;
        while ((n=unzReadCurrentFile(z,buf,sizeof buf)) > 0) {
            if ((uint64_t)n > limit || fwrite(buf,1,n,out) != (size_t)n) break;
            limit -= n;
        }
        rc = fclose(out) || n != 0;
    }
    return unzCloseCurrentFile(z) || rc;
}
void ng_close(void *handle) {
    Cursor *c = handle;
    unzClose(c->zip); free(c);
}
static void flush_second(void *context, NGSink sink, NGSecond s) {
    if (!s.count) return;
    s.mean /= s.count;
    double norm = hypot(s.x,hypot(s.y,s.z));
    if (norm > 1e-10) { s.x/=norm; s.y/=norm; s.z/=norm; }
    else s.x=s.y=s.z=NAN;
    sink(context,s);
}
// Fixed buffers, one accumulator. Sensor Logger writes monotonic nanoseconds.
int ng_reduce(const char *path, void *context, NGSink sink, int *bad) {
    FILE *f = fopen(path,"rb");
    if (!f) return -1;
    char buf[4096]; NGSecond s = {0}; int idx[4]={-1,-1,-1,-1};
    if (!fgets(buf,sizeof buf,f)) { fclose(f); return -1; }
    char *p=buf; if (!strncmp(p,"\xef\xbb\xbf",3)) p+=3;
    int column=0;
    for (char *t; (t=strsep(&p,",")); column++) {
        t+=strspn(t," \""); t[strcspn(t," \"\r\n")]=0;
        const char *keys[]={"time","x","y","z"};
        for(int k=0;k<4;k++) if(!strcmp(t,keys[k])) idx[k]=column;
    }
    for(int k=0;k<4;k++) if(idx[k]<0){ fclose(f); return -2; }
    while(fgets(buf,sizeof buf,f)){
        if(!strchr(buf,'\n') && !feof(f)) { fclose(f); return -3; }
        p=buf; int i=0, valid=0; int64_t sec=0; double a[3]={0};
        for(char *t; (t=strsep(&p,",")); i++) {
            for(int k=0;k<4;k++) if(i==idx[k]){
                t+=strspn(t," \""); char *end; errno=0;
                if(k==0) sec=strtoll(t,&end,10)/1000000000LL;
                else a[k-1]=strtod(t,&end);
                if(end!=t && !errno && !end[strspn(end," \"\r\n")] &&
                   (k==0 || (isfinite(a[k-1]) && fabs(a[k-1])<1e6))) valid++;
            }
        }
        if(valid!=4 || sec<946684800 || sec>4102444800LL){ (*bad)++; continue; }
        if(sec<s.second){ fclose(f); return -4; }
        if(sec!=s.second){ flush_second(context,sink,s); s=(NGSecond){.second=sec}; }
        double m=sqrt(a[0]*a[0]+a[1]*a[1]+a[2]*a[2]);
        s.mean+=m; s.peak=fmax(s.peak,m); s.count++;
        s.x+=a[0]; s.y+=a[1]; s.z+=a[2];
    }
    flush_second(context,sink,s);
    int rc = ferror(f) || !s.count; fclose(f); return rc;
}
