#include <errno.h>
#include <signal.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/signalfd.h>
#include <unistd.h>

/* Thin libc shim: the Zig side never needs to know struct epoll_event or
 * signalfd_siginfo layouts. epoll is level-triggered (EPOLLIN default). */

int darth_epoll_create(void) {
    return epoll_create1(EPOLL_CLOEXEC);
}

int darth_epoll_add(int epfd, int fd) {
    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = EPOLLIN;
    ev.data.fd = fd;
    return epoll_ctl(epfd, EPOLL_CTL_ADD, fd, &ev);
}

int darth_epoll_wait(int epfd, int *out_fds, int max) {
    if (max <= 0) return -1;
    if (max > 8) max = 8;
    struct epoll_event evs[8];
    int n;
    do {
        n = epoll_wait(epfd, evs, max, -1);
    } while (n < 0 && errno == EINTR);
    if (n < 0) return -1;
    for (int i = 0; i < n; i++) out_fds[i] = evs[i].data.fd;
    return n;
}

int darth_signalfd_create(void) {
    sigset_t mask;
    sigemptyset(&mask);
    sigaddset(&mask, SIGINT);
    sigaddset(&mask, SIGTERM);
    sigaddset(&mask, SIGCHLD);
    if (sigprocmask(SIG_BLOCK, &mask, NULL) < 0) return -1;
    return signalfd(-1, &mask, SFD_NONBLOCK | SFD_CLOEXEC);
}

/* Drain queued signals until EAGAIN. Returns bitmask: 1=SIGINT, 2=SIGTERM,
 * 4=SIGCHLD, or -1 on read error. */
int darth_signalfd_drain(int fd) {
    int seen = 0;
    for (;;) {
        struct signalfd_siginfo si;
        ssize_t r = read(fd, &si, sizeof(si));
        if (r < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
            if (errno == EINTR) continue;
            return -1;
        }
        if (r != (ssize_t)sizeof(si)) break;
        if (si.ssi_signo == SIGINT) seen |= 1;
        else if (si.ssi_signo == SIGTERM) seen |= 2;
        else if (si.ssi_signo == SIGCHLD) seen |= 4;
    }
    return seen;
}
