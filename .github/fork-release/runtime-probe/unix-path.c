/* Exercise the runtime's path selection without touching filesystem links. */
#include <assert.h>
#include <stdlib.h>
#include <string.h>
#include <sys/auxv.h>
#include <sys/stat.h>

static int resolve_proc;
static int proc_exists;
static int fallback_calls;

static char* resolve_fixture(const char* path, char* unused)
{
    (void)unused;
    if (strcmp(path, "/proc/self/exe") == 0)
        return resolve_proc ? strdup("/fixture/runtime") : NULL;
    assert(strcmp(path, "/fixture/fallback") == 0);
    return strdup(path);
}

static int stat_fixture(const char* path, struct stat* unused)
{
    (void)unused;
    assert(strcmp(path, "/proc/self/exe") == 0);
    return proc_exists ? 0 : -1;
}

static unsigned long aux_fixture(unsigned long type)
{
    assert(type == AT_EXECFN);
    fallback_calls++;
    return (unsigned long)"/fixture/fallback";
}

#define realpath resolve_fixture
#define lstat stat_fixture
#define getauxval aux_fixture
#define HAVE_GETAUXVAL 1
#include "minipal/getexepath.h"

int main(void)
{
    resolve_proc = 1;
    proc_exists = 1;
    char* path = minipal_getexepath();
    assert(path && strcmp(path, "/fixture/runtime") == 0 && fallback_calls == 0);
    free(path);

    resolve_proc = 0;
    assert(minipal_getexepath() == NULL && fallback_calls == 0);

    proc_exists = 0;
    path = minipal_getexepath();
    assert(path && strcmp(path, "/fixture/fallback") == 0 && fallback_calls == 1);
    free(path);
}
