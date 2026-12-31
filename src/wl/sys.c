#include <errno.h>
#include <fcntl.h>
#include <time.h>
#include <unistd.h>

/* Reads up to max bytes from path into buf; returns byte count or -1. */
int darth_read_file(const char *path, char *buf, unsigned long max) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    unsigned long total = 0;
    while (total < max) {
        ssize_t n = read(fd, buf + total, max - total);
        if (n < 0) {
            if (errno == EINTR) continue;
            close(fd);
            return -1;
        }
        if (n == 0) break;
        total += (unsigned long)n;
    }
    close(fd);
    return (int)total;
}

/* Writes the local calendar date; returns 0 on success and -1 on failure. */
int darth_local_date(int *year, int *month, int *day) {
    time_t now = time(NULL);
    if (now == (time_t)-1) return -1;
    struct tm local;
    if (!localtime_r(&now, &local)) return -1;
    *year = local.tm_year + 1900;
    *month = local.tm_mon + 1;
    *day = local.tm_mday;
    return 0;
}
