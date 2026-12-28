#pragma once
#include <stdint.h>
typedef struct { int64_t second; double peak, mean, x,y,z; int count; } NGSecond;
typedef void (*NGSink)(void *, NGSecond);
int ng_reduce(const char *path, void *context, NGSink sink, int *bad);
void *ng_open(const char *path);
int ng_next(void *handle, char *name, int length);
int ng_copy(void *handle, const char *path, uint64_t limit);
void ng_close(void *handle);
