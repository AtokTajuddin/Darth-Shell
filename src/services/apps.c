#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#define APPS_CAPACITY 512
#define APPS_MAX_DEPTH 4
#define APPS_MAX_PIDS 16
#define APPS_DESKTOP_MAX 16384
#define APPS_ARGV_MAX 64

struct darth_app {
    uint32_t id;
    char name[96];
    char exec[512];
    char icon[128];
    char comment[160];
    char desktop_id[160];
    uint8_t terminal;
};

/* One fixed index per process; 512 entries of about 1 KiB each. */
_Static_assert(sizeof(struct darth_app) == 1064, "darth_app ABI size");
_Static_assert(offsetof(struct darth_app, exec) == 100, "darth_app exec offset");
_Static_assert(offsetof(struct darth_app, desktop_id) == 900, "darth_app desktop_id offset");
_Static_assert(offsetof(struct darth_app, terminal) == 1060, "darth_app terminal offset");

struct apps {
    struct darth_app items[APPS_CAPACITY];
    int count;
    uint32_t next_id;
};

/* Intermediate children from double-fork launches, process-wide so
   darth_apps_reap() can wait only on pids this module created and never
   steal exit status from unrelated shell children. */
static pid_t launched_pids[APPS_MAX_PIDS];

struct entry {
    char name[96];
    char exec[512];
    char icon[128];
    char comment[160];
    uint8_t terminal;
    uint8_t has_name;
    uint8_t has_exec;
    uint8_t is_application;
    uint8_t invalid;
};

int darth_apps_reload(struct apps *state);
int darth_apps_reap(void);

static void copy_text(char *dst, size_t size, const char *src) {
    if (size == 0) return;
    if (!src) {
        dst[0] = 0;
        return;
    }
    size_t n = strlen(src);
    if (n >= size) n = size - 1;
    memcpy(dst, src, n);
    dst[n] = 0;
}

static int has_nonspace(const char *s) {
    if (!s) return 0;
    for (; *s; ++s)
        if (*s != ' ' && *s != '\t' && *s != '\n' && *s != '\r') return 1;
    return 0;
}

static int ends_with(const char *s, const char *suffix) {
    size_t a = strlen(s), b = strlen(suffix);
    return a >= b && strcmp(s + a - b, suffix) == 0;
}

static int is_field_code(char c) {
    return c && strchr("fFuUdDnNcikvm", c) != NULL;
}

/* Remove desktop entry field codes from an Exec value, keeping quoting so the
   launcher can split it again. %% becomes a literal percent sign and
   backslash escapes stay intact for the splitter. */
static void clean_exec(char *out, size_t size, const char *in) {
    size_t n = 0;
    size_t len = strlen(in);
    for (size_t i = 0; i < len && n + 1 < size; ++i) {
        char c = in[i];
        if (c == '\\' && i + 1 < len && n + 2 < size) {
            out[n++] = in[i++];
            out[n++] = in[i];
            continue;
        }
        if (c == '%' && i + 1 < len) {
            char code = in[i + 1];
            if (code == '%') {
                out[n++] = '%';
                i += 1;
                continue;
            }
            if (is_field_code(code)) {
                i += 1;
                continue;
            }
        }
        out[n++] = c;
    }
    out[n] = 0;
}

static int has_desktop_id(struct apps *state, const char *id) {
    for (int i = 0; i < state->count; ++i)
        if (strcmp(state->items[i].desktop_id, id) == 0) return 1;
    return 0;
}

static int parse_desktop_file(struct apps *state, const char *path, const char *desktop_id) {
    if (state->count >= APPS_CAPACITY) return 0;
    char text[APPS_DESKTOP_MAX];
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    size_t len = 0;
    while (len + 1 < sizeof(text)) {
        ssize_t n = read(fd, text + len, sizeof(text) - 1 - len);
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (n == 0) break;
        len += (size_t)n;
    }
    close(fd);
    text[len] = 0;

    struct entry item;
    memset(&item, 0, sizeof(item));
    int in_main = 0;
    char *line = text;
    while (line && *line) {
        char *nl = strchr(line, '\n');
        if (nl) *nl = 0;
        size_t line_len = strlen(line);
        if (line_len > 0 && line[line_len - 1] == '\r') line[line_len - 1] = 0;
        if (line[0] == '[') {
            in_main = strcmp(line, "[Desktop Entry]") == 0;
        } else if (in_main && line[0] != '#' && line[0] != 0) {
            char *eq = strchr(line, '=');
            if (eq) {
                *eq = 0;
                char *key = line;
                while (*key == ' ' || *key == '\t') key++;
                const char *value = eq + 1;
                if (strcmp(key, "Name") == 0) {
                    copy_text(item.name, sizeof(item.name), value);
                    item.has_name = has_nonspace(item.name);
                } else if (strcmp(key, "Exec") == 0) {
                    clean_exec(item.exec, sizeof(item.exec), value);
                    item.has_exec = has_nonspace(item.exec);
                } else if (strcmp(key, "Icon") == 0) {
                    copy_text(item.icon, sizeof(item.icon), value);
                } else if (strcmp(key, "Comment") == 0) {
                    copy_text(item.comment, sizeof(item.comment), value);
                } else if (strcmp(key, "Terminal") == 0) {
                    item.terminal = strcmp(value, "true") == 0;
                } else if (strcmp(key, "NoDisplay") == 0) {
                    if (strcmp(value, "true") == 0) item.invalid = 1;
                } else if (strcmp(key, "Hidden") == 0) {
                    if (strcmp(value, "true") == 0) item.invalid = 1;
                } else if (strcmp(key, "Type") == 0) {
                    item.is_application = strcmp(value, "Application") == 0;
                }
            }
        }
        line = nl ? nl + 1 : NULL;
    }

    if (item.invalid || !item.is_application || !item.has_name || !item.has_exec) return 0;
    if (has_desktop_id(state, desktop_id)) return 0;

    struct darth_app *app = &state->items[state->count];
    memset(app, 0, sizeof(*app));
    state->next_id += 1;
    if (state->next_id == 0) state->next_id = 1;
    app->id = state->next_id;
    copy_text(app->name, sizeof(app->name), item.name);
    copy_text(app->exec, sizeof(app->exec), item.exec);
    copy_text(app->icon, sizeof(app->icon), item.icon);
    copy_text(app->comment, sizeof(app->comment), item.comment);
    copy_text(app->desktop_id, sizeof(app->desktop_id), desktop_id);
    app->terminal = item.terminal;
    state->count += 1;
    return 1;
}

static void build_desktop_id(char *out, size_t size, const char *rel, const char *name) {
    char combined[1024];
    if (rel && rel[0])
        snprintf(combined, sizeof(combined), "%s/%s", rel, name);
    else
        snprintf(combined, sizeof(combined), "%s", name);
    size_t n = 0;
    for (size_t i = 0; combined[i] && n + 1 < size; ++i)
        out[n++] = combined[i] == '/' ? '-' : combined[i];
    out[n] = 0;
}

static void scan_dir(struct apps *state, const char *dir, const char *rel, int depth) {
    if (state->count >= APPS_CAPACITY || depth > APPS_MAX_DEPTH) return;
    DIR *handle = opendir(dir);
    if (!handle) return;
    struct dirent *ent;
    while ((ent = readdir(handle)) != NULL && state->count < APPS_CAPACITY) {
        const char *name = ent->d_name;
        if (name[0] == '.') continue;
        char full[4096];
        if (snprintf(full, sizeof(full), "%s/%s", dir, name) >= (int)sizeof(full)) continue;
        struct stat st;
        if (stat(full, &st) != 0) continue;
        char next_rel[2048];
        int rel_len = rel && rel[0]
            ? snprintf(next_rel, sizeof(next_rel), "%s/%s", rel, name)
            : snprintf(next_rel, sizeof(next_rel), "%s", name);
        if (rel_len < 0 || rel_len >= (int)sizeof(next_rel)) continue;
        if (S_ISDIR(st.st_mode)) {
            if (depth < APPS_MAX_DEPTH) scan_dir(state, full, next_rel, depth + 1);
        } else if (S_ISREG(st.st_mode)) {
            if (!ends_with(name, ".desktop")) continue;
            char id[160];
            build_desktop_id(id, sizeof(id), rel ? rel : "", name);
            parse_desktop_file(state, full, id);
        }
    }
    closedir(handle);
}

static void scan_applications_dir(struct apps *state, const char *base) {
    char dir[4096];
    if (snprintf(dir, sizeof(dir), "%s/applications", base) >= (int)sizeof(dir)) return;
    scan_dir(state, dir, "", 0);
}

static int compare_apps(const void *pa, const void *pb) {
    const struct darth_app *a = pa;
    const struct darth_app *b = pb;
    int c = strcasecmp(a->name, b->name);
    if (c != 0) return c;
    return strcmp(a->desktop_id, b->desktop_id);
}

struct apps *darth_apps_create(void) {
    struct apps *state = calloc(1, sizeof(*state));
    if (!state) return NULL;
    darth_apps_reload(state);
    return state;
}

void darth_apps_destroy(struct apps *state) {
    free(state);
}

int darth_apps_count(struct apps *state) {
    return state ? state->count : 0;
}

int darth_apps_get(struct apps *state, int index, struct darth_app *out) {
    if (!state || !out || index < 0 || index >= state->count) return -EINVAL;
    *out = state->items[index];
    return 0;
}

int darth_apps_reload(struct apps *state) {
    if (!state) return -EINVAL;
    state->count = 0;
    state->next_id = 0;

    const char *data_home = getenv("XDG_DATA_HOME");
    if (data_home && data_home[0]) {
        scan_applications_dir(state, data_home);
    } else {
        const char *home = getenv("HOME");
        if (home && home[0]) {
            char base[2048];
            if (snprintf(base, sizeof(base), "%s/.local/share", home) < (int)sizeof(base))
                scan_applications_dir(state, base);
        }
    }

    const char *data_dirs = getenv("XDG_DATA_DIRS");
    if (!data_dirs || !data_dirs[0]) data_dirs = "/usr/local/share:/usr/share";
    const char *cursor = data_dirs;
    while (*cursor && state->count < APPS_CAPACITY) {
        const char *colon = strchr(cursor, ':');
        size_t len = colon ? (size_t)(colon - cursor) : strlen(cursor);
        if (len > 0 && len < 2048) {
            char base[2048];
            memcpy(base, cursor, len);
            base[len] = 0;
            scan_applications_dir(state, base);
        }
        if (!colon) break;
        cursor = colon + 1;
    }

    qsort(state->items, (size_t)state->count, sizeof(state->items[0]), compare_apps);
    return 0;
}

/* Split a cleaned Exec string into argv in place, honouring double quotes,
   single quotes and backslash escapes. Empty tokens are dropped. */
static int split_exec(char *buf, char *argv[APPS_ARGV_MAX]) {
    int argc = 0;
    char *p = buf;
    while (*p) {
        while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
        if (!*p) break;
        if (argc >= APPS_ARGV_MAX - 1) break;
        char *start = p;
        char *out = p;
        char quote = 0;
        while (*p) {
            char c = *p;
            if (quote) {
                if (c == quote) {
                    quote = 0;
                    p++;
                } else if (c == '\\' && quote == '"' && p[1]) {
                    *out++ = p[1];
                    p += 2;
                } else {
                    *out++ = c;
                    p++;
                }
            } else if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
                break;
            } else if (c == '"' || c == '\'') {
                quote = c;
                p++;
            } else if (c == '\\' && p[1]) {
                *out++ = p[1];
                p += 2;
            } else {
                *out++ = c;
                p++;
            }
        }
        if (*p) p++;
        size_t token_len = (size_t)(out - start);
        *out = 0;
        if (token_len > 0) argv[argc++] = start;
    }
    argv[argc] = NULL;
    return argc;
}

static int find_app_index(struct apps *state, uint32_t id) {
    for (int i = 0; i < state->count; ++i)
        if (state->items[i].id == id) return i;
    return -1;
}

static void record_pid(pid_t pid) {
    for (int attempt = 0; attempt < 2; ++attempt) {
        for (int i = 0; i < APPS_MAX_PIDS; ++i) {
            if (launched_pids[i] <= 0) {
                launched_pids[i] = pid;
                return;
            }
        }
        darth_apps_reap();
    }
}

int darth_apps_reap(void) {
    int reaped = 0;
    for (int i = 0; i < APPS_MAX_PIDS; ++i) {
        pid_t pid = launched_pids[i];
        if (pid <= 0) continue;
        int status = 0;
        pid_t r = waitpid(pid, &status, WNOHANG);
        if (r == pid || (r < 0 && errno == ECHILD)) {
            launched_pids[i] = 0;
            if (r == pid) reaped += 1;
        }
    }
    return reaped;
}

static void exec_child(char *const argv[]) {
    int devnull = open("/dev/null", O_RDWR);
    if (devnull >= 0) {
        dup2(devnull, STDIN_FILENO);
        dup2(devnull, STDOUT_FILENO);
        dup2(devnull, STDERR_FILENO);
        if (devnull > STDERR_FILENO) close(devnull);
    }
    execvp(argv[0], argv);
    _exit(127);
}

/* Launch an indexed application directly with execvp (never through
   /bin/sh -c). A double fork detaches the child from the shell so it does
   not keep inherited pipes or become a shell zombie. Terminal=true entries
   run as "$TERMINAL -e <Exec argv...>"; they fail with -ENOTSUP when
   $TERMINAL is unset or empty. Returns 0 once fork succeeded. */
int darth_apps_launch(struct apps *state, uint32_t id) {
    if (!state) return -EINVAL;
    int index = find_app_index(state, id);
    if (index < 0) return -ENOENT;
    const struct darth_app *app = &state->items[index];

    char exec_copy[512];
    memcpy(exec_copy, app->exec, sizeof(exec_copy));
    exec_copy[sizeof(exec_copy) - 1] = 0;
    char *argv[APPS_ARGV_MAX];
    int argc = split_exec(exec_copy, argv);
    if (argc <= 0 || !argv[0]) return -EINVAL;

    char term_buf[512];
    char *term_argv[APPS_ARGV_MAX];
    char *final_argv[APPS_ARGV_MAX];
    char *const *launch_argv = argv;
    if (app->terminal) {
        const char *terminal = getenv("TERMINAL");
        if (!terminal || !terminal[0]) return -ENOTSUP;
        copy_text(term_buf, sizeof(term_buf), terminal);
        int term_argc = split_exec(term_buf, term_argv);
        if (term_argc <= 0 || term_argc + 2 + argc >= APPS_ARGV_MAX) return -EINVAL;
        int n = 0;
        for (int i = 0; i < term_argc; ++i) final_argv[n++] = term_argv[i];
        final_argv[n++] = "-e";
        for (int i = 0; i < argc; ++i) final_argv[n++] = argv[i];
        final_argv[n] = NULL;
        launch_argv = final_argv;
    }

    pid_t pid = fork();
    if (pid < 0) return -errno;
    if (pid == 0) {
        setsid();
        pid_t grandchild = fork();
        if (grandchild < 0) _exit(127);
        if (grandchild > 0) _exit(0);
        exec_child(launch_argv);
        _exit(127);
    }
    record_pid(pid);
    return 0;
}
