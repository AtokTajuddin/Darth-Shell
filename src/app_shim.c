#include <errno.h>
#include <signal.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/signalfd.h>
#include <unistd.h>
#include <sys/timerfd.h>
#include <time.h>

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

/* Toggle EPOLLOUT interest on a registered fd (EPOLLIN only when on == 0). */
int darth_epoll_set_out(int epfd, int fd, int on) {
    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = EPOLLIN | (on ? EPOLLOUT : 0);
    ev.data.fd = fd;
    return epoll_ctl(epfd, EPOLL_CTL_MOD, fd, &ev);
}

/* Wait for events and report per-fd readiness: bit 1 = readable
 * (EPOLLIN/EPOLLHUP/EPOLLERR), bit 2 = writable (EPOLLOUT). */
int darth_epoll_wait_events(int epfd, int *out_fds, int *out_events, int max) {
    if (max <= 0) return -1;
    if (max > 8) max = 8;
    struct epoll_event evs[8];
    int n;
    do {
        n = epoll_wait(epfd, evs, max, -1);
    } while (n < 0 && errno == EINTR);
    if (n < 0) return -1;
    for (int i = 0; i < n; i++) {
        out_fds[i] = evs[i].data.fd;
        int bits = 0;
        if (evs[i].events & (EPOLLIN | EPOLLHUP | EPOLLERR)) bits |= 1;
        if (evs[i].events & EPOLLOUT) bits |= 2;
        out_events[i] = bits;
    }
    return n;
}

/* True when the errno of the preceding call was EAGAIN/EWOULDBLOCK. */
int darth_errno_is_again(void) {
    return (errno == EAGAIN || errno == EWOULDBLOCK) ? 1 : 0;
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

int darth_timer_create(void) {
    return timerfd_create(CLOCK_REALTIME, TFD_NONBLOCK | TFD_CLOEXEC);
}

int darth_timer_arm(int fd, unsigned retry_ms) {
    struct timespec now;
    if (clock_gettime(CLOCK_REALTIME, &now) < 0) return -1;
    struct itimerspec timer = {0};
    timer.it_value.tv_sec = (now.tv_sec / 60 + 1) * 60;
    if (retry_ms) {
        time_t retry = now.tv_sec + retry_ms / 1000;
        long ns = now.tv_nsec + (retry_ms % 1000) * 1000000L;
        retry += ns / 1000000000L;
        if (retry < timer.it_value.tv_sec) {
            timer.it_value.tv_sec = retry;
            timer.it_value.tv_nsec = ns % 1000000000L;
        }
    }
    return timerfd_settime(fd, TFD_TIMER_ABSTIME | TFD_TIMER_CANCEL_ON_SET, &timer, NULL);
}

/* Relative one-shot timer in ms; ms == 0 disarms any pending expiration. */
int darth_timer_set(int fd, unsigned ms) {
    struct itimerspec timer = {0};
    if (ms > 0) {
        timer.it_value.tv_sec = ms / 1000;
        timer.it_value.tv_nsec = (long)(ms % 1000) * 1000000L;
    }
    return timerfd_settime(fd, 0, &timer, NULL);
}

void darth_timer_drain(int fd) {
    uint64_t expirations;
    while (read(fd, &expirations, sizeof(expirations)) < 0 && errno == EINTR) {}
}
