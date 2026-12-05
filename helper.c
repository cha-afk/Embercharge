// Runs as root for a moment whenever the requested level changes, and every 2 minutes.
// Its only input is a number from 50 to 100 in one file. Anything else is ignored.
#include "smc.h"
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define REQUEST "/Library/Application Support/Embercharge/limit"

static int parse(const char *path) {
    char b[8];
    struct stat st;
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return -1;
    ssize_t n = fstat(fd, &st) == 0 && S_ISREG(st.st_mode) ? read(fd, b, sizeof b) : -1;
    close(fd);
    if (n > 0 && b[n - 1] == '\n') n--;
    if (n < 2 || n > 3) return -1;
    int v = 0;
    for (ssize_t i = 0; i < n; i++) {
        if (b[i] < '0' || b[i] > '9') return -1;
        v = v * 10 + (b[i] - '0');
    }
    return v >= 50 && v <= 100 ? v : -1;
}

int main(int argc, char **argv) {
    if (argc == 3 && !strcmp(argv[1], "--parse")) { printf("%d\n", parse(argv[2])); return 0; }  // test only
    int level = argc == 2 && !strcmp(argv[1], "--reset") ? 100 : parse(REQUEST);
    if (level < 0) return 0;
    if (smc_set_limit(level)) { fprintf(stderr, "could not set limit to %d\n", level); return 1; }
    return 0;
}
