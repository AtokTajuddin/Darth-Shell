#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/statvfs.h>
#include <time.h>
#include <unistd.h>

#define STATS_BUFFER 8192

struct darth_stats {
    uint32_t cpu_pct;
    uint64_t ram_used_kb;
    uint64_t ram_total_kb;
    uint32_t disk_pct;
    uint64_t net_rx_bps;
    uint64_t net_tx_bps;
};

struct darth_stats_state {
    int have_cpu;
    unsigned long long cpu_total;
    unsigned long long cpu_idle;
    int have_net;
    uint64_t net_rx_bytes;
    uint64_t net_tx_bytes;
    uint64_t net_time_ms;
};

static uint64_t now_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) < 0) return 0;
    return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
}

static int read_text(const char *path, char *buf, size_t size) {
    if (size == 0) return -1;
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    size_t len = 0;
    while (len + 1 < size) {
        ssize_t n = read(fd, buf + len, size - 1 - len);
        if (n < 0) {
            if (errno == EINTR) continue;
            close(fd);
            return -1;
        }
        if (n == 0) break;
        len += (size_t)n;
    }
    close(fd);
    buf[len] = 0;
    return (int)len;
}

static int read_cpu(struct darth_stats_state *state, uint32_t *out_pct) {
    char buf[1024];
    if (read_text("/proc/stat", buf, sizeof(buf)) < 0) return -1;
    unsigned long long user = 0, nice = 0, system = 0, idle = 0;
    unsigned long long iowait = 0, irq = 0, softirq = 0, steal = 0;
    int fields = sscanf(buf, "cpu %llu %llu %llu %llu %llu %llu %llu %llu",
                        &user, &nice, &system, &idle, &iowait, &irq, &softirq, &steal);
    if (fields < 4) return -1;
    unsigned long long total = user + nice + system + idle + iowait + irq + softirq + steal;
    unsigned long long idle_all = idle + iowait;
    uint32_t pct = 0;
    if (state->have_cpu && total > state->cpu_total) {
        unsigned long long dt = total - state->cpu_total;
        unsigned long long di = idle_all >= state->cpu_idle ? idle_all - state->cpu_idle : 0;
        if (di > dt) di = dt;
        unsigned long long busy = dt - di;
        pct = (uint32_t)((busy * 100 + dt / 2) / dt);
        if (pct > 100) pct = 100;
    }
    state->have_cpu = 1;
    state->cpu_total = total;
    state->cpu_idle = idle_all;
    *out_pct = pct;
    return 0;
}

static int read_mem(uint64_t *used_kb, uint64_t *total_kb) {
    char buf[2048];
    if (read_text("/proc/meminfo", buf, sizeof(buf)) < 0) return -1;
    unsigned long long total = 0, available = 0, free_kb = 0, buffers = 0, cached = 0;
    int has_total = 0, has_available = 0;
    char *line = buf;
    while (line && *line) {
        unsigned long long value = 0;
        if (sscanf(line, "MemTotal: %llu", &value) == 1) {
            total = value;
            has_total = 1;
        } else if (sscanf(line, "MemAvailable: %llu", &value) == 1) {
            available = value;
            has_available = 1;
        } else if (sscanf(line, "MemFree: %llu", &value) == 1) {
            free_kb = value;
        } else if (sscanf(line, "Buffers: %llu", &value) == 1) {
            buffers = value;
        } else if (sscanf(line, "Cached: %llu", &value) == 1) {
            cached = value;
        }
        char *nl = strchr(line, '\n');
        line = nl ? nl + 1 : NULL;
    }
    if (!has_total) return -1;
    if (!has_available) available = free_kb + buffers + cached;
    if (available > total) available = total;
    *total_kb = total;
    *used_kb = total - available;
    return 0;
}

static int read_disk(uint32_t *out_pct) {
    struct statvfs vfs;
    if (statvfs("/", &vfs) != 0) return -1;
    uint64_t blocks = vfs.f_blocks;
    uint64_t bfree = vfs.f_bfree;
    uint64_t bavail = vfs.f_bavail;
    if (blocks == 0) {
        *out_pct = 0;
        return 0;
    }
    if (bfree > blocks) bfree = blocks;
    uint64_t used = blocks - bfree;
    uint64_t denom = used + bavail;
    uint64_t pct = denom ? (used * 100 + denom / 2) / denom : 0;
    if (pct > 100) pct = 100;
    *out_pct = (uint32_t)pct;
    return 0;
}

static int read_net(uint64_t *rx_out, uint64_t *tx_out) {
    char buf[STATS_BUFFER];
    if (read_text("/proc/net/dev", buf, sizeof(buf)) < 0) return -1;
    uint64_t rx_total = 0, tx_total = 0;
    int lines = 0;
    char *line = buf;
    while (line && *line) {
        char *nl = strchr(line, '\n');
        if (nl) *nl = 0;
        char *colon = strchr(line, ':');
        if (colon && lines >= 2) {
            *colon = 0;
            char *name = line;
            while (*name == ' ' || *name == '\t') name++;
            char *end = name + strlen(name);
            while (end > name && (end[-1] == ' ' || end[-1] == '\t')) *--end = 0;
            if (strcmp(name, "lo") != 0) {
                unsigned long long v[9] = {0};
                /* Field 1 is rx_bytes and field 9 is tx_bytes after the colon. */
                if (sscanf(colon + 1, "%llu %llu %llu %llu %llu %llu %llu %llu %llu",
                           &v[0], &v[1], &v[2], &v[3], &v[4], &v[5], &v[6], &v[7], &v[8]) == 9) {
                    rx_total += v[0];
                    tx_total += v[8];
                }
            }
        }
        lines += 1;
        line = nl ? nl + 1 : NULL;
    }
    *rx_out = rx_total;
    *tx_out = tx_total;
    return 0;
}

struct darth_stats_state *darth_stats_create(void) {
    return calloc(1, sizeof(struct darth_stats_state));
}

void darth_stats_destroy(struct darth_stats_state *state) {
    free(state);
}

int darth_stats_sample(struct darth_stats_state *state, struct darth_stats *out) {
    if (!state || !out) return -1;
    struct darth_stats value;
    memset(&value, 0, sizeof(value));
    if (read_cpu(state, &value.cpu_pct) < 0) return -1;
    if (read_mem(&value.ram_used_kb, &value.ram_total_kb) < 0) return -1;
    if (read_disk(&value.disk_pct) < 0) return -1;
    uint64_t rx = 0, tx = 0;
    if (read_net(&rx, &tx) == 0) {
        uint64_t now = now_ms();
        if (state->have_net && now > state->net_time_ms) {
            uint64_t drx = rx >= state->net_rx_bytes ? rx - state->net_rx_bytes : 0;
            uint64_t dtx = tx >= state->net_tx_bytes ? tx - state->net_tx_bytes : 0;
            uint64_t dt = now - state->net_time_ms;
            value.net_rx_bps = drx * 1000u / dt;
            value.net_tx_bps = dtx * 1000u / dt;
        }
        state->have_net = 1;
        state->net_rx_bytes = rx;
        state->net_tx_bytes = tx;
        state->net_time_ms = now;
    }
    *out = value;
    return 0;
}
