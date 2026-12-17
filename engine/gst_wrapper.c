#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#ifndef READY
#define READY "/mnt/us/btaudio/run/engine.ready"
#endif
#ifndef PIDFILE
#define PIDFILE "/mnt/us/btaudio/run/engine.pid"
#endif
#ifndef STATUS
#define STATUS "/mnt/us/btaudio/run/engine.status"
#endif
#ifndef PCM_FIFO
#define PCM_FIFO "/tmp/kindle_audio.fifo"
#endif
#define MAX_ARGS 4096

#ifdef ORIGINAL
static char original_path[4096] = ORIGINAL;
#else
static char original_path[4096];
#endif

static void load_original_path(void) {
#ifndef ORIGINAL
    char executable_path[4096];
    ssize_t n = readlink("/proc/self/exe", executable_path, sizeof(executable_path) - 1);
    if (n <= 0 || (size_t)n >= sizeof(executable_path) - 16) return;
    executable_path[n] = '\\0';
    memcpy(original_path, executable_path, (size_t)n);
    memcpy(original_path + n, ".bta-orig", sizeof(".bta-orig"));
#endif
}

static int engine_is_healthy(void) {
    char pid_text[32];
    char proc_path[64];
    char cmdline[4096];
    struct stat st;
    FILE *f;
    long pid;
    size_t n;

    if (access(READY, F_OK) != 0) return 0;
    f = fopen(PIDFILE, "r");
    if (!f) return 0;
    if (!fgets(pid_text, sizeof(pid_text), f)) {
        fclose(f);
        return 0;
    }
    fclose(f);
    pid = strtol(pid_text, NULL, 10);
    if (pid <= 1 || kill((pid_t)pid, 0) != 0) return 0;

    snprintf(proc_path, sizeof(proc_path), "/proc/%ld/cmdline", pid);
    f = fopen(proc_path, "rb");
    if (!f) return 0;
    n = fread(cmdline, 1, sizeof(cmdline) - 1, f);
    fclose(f);
    for (size_t j = 0; j < n; ++j) if (cmdline[j] == '\0') cmdline[j] = ' ';
    cmdline[n] = '\0';
    if (!strstr(cmdline, "engine.dist/main.bin")) return 0;

    if (stat(STATUS, &st) != 0) return 0;
    if (time(NULL) - st.st_mtime > 10) return 0;
    return 1;
}

static void exec_original(int argc, char **argv) {
    (void)argc;
    char *original_argv[MAX_ARGS];
    if (argc >= MAX_ARGS) _exit(127);
    memcpy(original_argv, argv, (size_t)argc * sizeof(char *));
    original_argv[0] = original_path;
    original_argv[argc] = NULL;
    execv(original_path, original_argv);
    fprintf(stderr, "Bluetooth audio wrapper: cannot execute original gst-launch-1.0: %s\n",
            strerror(errno));
    _exit(127);
}

int main(int argc, char **argv) {
    int i, out = 0, found = 0;
    char **next_argv;

    load_original_path();
    if (!engine_is_healthy()) exec_original(argc, argv);

    for (i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "mixersink") == 0) {
            found = 1;
            break;
        }
    }
    if (!found) exec_original(argc, argv);

    /* mixersink is expected to be the terminal element. If it is followed
       by another pipeline element, preserve stock behavior rather than
       creating an invalid pipeline. */
    for (i = i + 1; i < argc; ++i) {
        if (strcmp(argv[i], "!") == 0) exec_original(argc, argv);
    }

    next_argv = calloc((size_t)argc + 16, sizeof(char *));
    if (!next_argv) exec_original(argc, argv);
    if (!original_path[0]) exec_original(argc, argv);
    next_argv[out++] = argv[0];

    for (i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "mixersink") != 0) {
            next_argv[out++] = argv[i];
            continue;
        }

        next_argv[out++] = "audioconvert";
        next_argv[out++] = "!";
        next_argv[out++] = "audioresample";
        next_argv[out++] = "!";
        next_argv[out++] = "audio/x-raw,format=S16LE,rate=44100,channels=2,layout=interleaved";
        next_argv[out++] = "!";
        next_argv[out++] = "filesink";
        next_argv[out++] = "location=" PCM_FIFO;
        next_argv[out++] = "sync=true";

        /* Drop mixersink-specific properties after the element name. */
        while (i + 1 < argc && strcmp(argv[i + 1], "!") != 0) ++i;
    }
    next_argv[out] = NULL;
    next_argv[0] = original_path;
    execv(original_path, next_argv);
    fprintf(stderr, "Bluetooth audio wrapper: gst-launch exec failed: %s\n",
            strerror(errno));
    _exit(127);
}
