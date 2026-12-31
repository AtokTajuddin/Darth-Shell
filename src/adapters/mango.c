#define _GNU_SOURCE
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static int spawn(char **args, int output) {
    posix_spawn_file_actions_t actions;
    if (posix_spawn_file_actions_init(&actions)) return -1;
    posix_spawnattr_t attr;
    if (posix_spawnattr_init(&attr)) {
        posix_spawn_file_actions_destroy(&actions);
        return -1;
    }
    sigset_t mask;
    sigemptyset(&mask);
    pid_t pid;
    int err = posix_spawnattr_setsigmask(&attr, &mask) ||
        posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK) ||
        posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) ||
        posix_spawnp(&pid, args[0], &actions, &attr, args, environ);
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);
    return err ? -1 : pid;
}

int darth_mango_watch(int *pid) {
    int pipefd[2];
    if (pipe2(pipefd, O_CLOEXEC) < 0) return -1;
    char *args[] = {"mmsg", "watch", "all-monitors", NULL};
    *pid = fcntl(pipefd[0], F_SETFL, O_NONBLOCK) < 0 ? -1 : spawn(args, pipefd[1]);
    close(pipefd[1]);
    if (*pid > 0) return pipefd[0];
    close(pipefd[0]);
    return -1;
}

void darth_mango_view(unsigned tag) {
    char command[24];
    snprintf(command, sizeof(command), "view,%u", tag);
    char *args[] = {"mmsg", "dispatch", command, NULL};
    int nullfd = open("/dev/null", O_WRONLY | O_CLOEXEC);
    if (nullfd < 0) return;
    spawn(args, nullfd);
    close(nullfd);
}

int darth_mango_reap(void) {
    return waitpid(-1, NULL, WNOHANG);
}
