#include <errno.h>
#include <fcntl.h>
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
