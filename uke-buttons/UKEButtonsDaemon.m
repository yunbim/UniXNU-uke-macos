// UKEButtonsDaemon — low-footprint user-space action daemon for UKE power/volume gestures.
//
// Polls kern.uke_buttons_seq / kern.uke_buttons_code (package/ButtonProbe.cpp):
//   code 1 -> open the system Screenshot UI (Shift-Command-5)
//   code 2 -> toggle the on-screen Assistive Control keyboard
//   code 3 -> full-screen screenshot (Shift-Command-3 equivalent)
//   code 4 -> toggle mute (hardware mute when available, otherwise volume 0 <-> saved level)
#import <CoreFoundation/CoreFoundation.h>
#import <CoreAudio/CoreAudio.h>

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <pthread/qos.h>
#include <limits.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/proc_info.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

static const char *kLogPath = "/tmp/ukebuttons.log";
static const char *kLockPath = "/tmp/ukebuttons.lock";
static const char *kAssistiveSuffix = "Assistive Control.app/Contents/MacOS/Assistive Control";
static const useconds_t kPollIntervalUs = 10000;

static long long monotonic_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void logmsg(const char *fmt, ...) {
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    time_t t = time(NULL);
    struct tm tmv;
    localtime_r(&t, &tmv);
    char ts[32];
    strftime(ts, sizeof(ts), "%Y-%m-%d %H:%M:%S", &tmv);
    FILE *f = fopen(kLogPath, "a");
    if (f) { fprintf(f, "%s %s\n", ts, buf); fclose(f); }
}

static void rotate_log_if_needed(void) {
    struct stat st;
    if (stat(kLogPath, &st) == 0 && st.st_size > 512 * 1024) {
        char old[PATH_MAX];
        snprintf(old, sizeof(old), "%s.old", kLogPath);
        rename(kLogPath, old);
    }
}

static int read_sysctl_int(const char *name, int *out) {
    int value = 0;
    size_t len = sizeof(value);
    if (sysctlbyname(name, &value, &len, NULL, 0) != 0) return -1;
    if (len != sizeof(value)) return -1;
    *out = value;
    return 0;
}

static int wait_child(pid_t pid, int *status) {
    for (;;) {
        pid_t r = waitpid(pid, status, 0);
        if (r == pid) return 0;
        if (r < 0 && errno == EINTR) continue;
        return -1;
    }
}

static int run_command(char *const argv[], int *out_status) {
    pid_t pid = 0;
    int rc = posix_spawn(&pid, argv[0], NULL, NULL, argv, environ);
    if (rc != 0) {
        logmsg("spawn %s failed: %s", argv[0], strerror(rc));
        return -1;
    }
    int status = 0;
    if (wait_child(pid, &status) != 0) {
        logmsg("waitpid %s failed: %s", argv[0], strerror(errno));
        return -1;
    }
    if (out_status) *out_status = status;
    return 0;
}

/* Event 3 (swapped): open Apple's Screenshot UI (Shift-Command-5).  The system owns the
   capture, so the daemon does not need Screen Recording (TCC) access. */
static void take_screenshot_ui(void) {
    logmsg("screenshot-ui: opening system Screenshot UI (Shift-Command-5)");
    char *argv[] = { "/usr/bin/open", "-a", "Screenshot", NULL };
    int status = 0;
    if (run_command(argv, &status) != 0) return;
    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
        logmsg("screenshot-ui: open -a Screenshot failed, status=%d", status);
        return;
    }
    logmsg("screenshot-ui: open -a Screenshot succeeded");
}

/* Lazy-load CoreGraphics only when the full-screenshot path actually needs to
   request Screen Recording permission.  This keeps the idle daemon free of the
   CoreGraphics framework. */
typedef bool (*CGPreflightFn)(void);
typedef bool (*CGRequestFn)(void);

static bool request_screen_recording_permission(void) {
    void *lib = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) {
        logmsg("full-screenshot: dlopen CoreGraphics failed: %s", dlerror());
        return false;
    }
    CGPreflightFn preflight = (CGPreflightFn)dlsym(lib, "CGPreflightScreenCaptureAccess");
    CGRequestFn request = (CGRequestFn)dlsym(lib, "CGRequestScreenCaptureAccess");
    const bool allowed = preflight ? preflight() : false;
    const bool requested = request ? request() : false;
    const bool newly_granted = !allowed && (requested || (preflight && preflight()));
    logmsg("full-screenshot: screen recording permission missing (preflight=%d request=%d newly_granted=%d); "
           "please allow UKE Buttons / UKEButtonsDaemon in System Settings > Privacy & Security > Screen & System Audio Recording, then press again",
           allowed ? 1 : 0, requested ? 1 : 0, newly_granted ? 1 : 0);
    dlclose(lib);
    return newly_granted;
}

static CFPropertyListRef copy_screencapture_pref(CFStringRef key) {
    return CFPreferencesCopyAppValue(key, CFSTR("com.apple.screencapture"));
}

static char *copy_pref_utf8(CFPropertyListRef value) {
    if (!value || CFGetTypeID(value) != CFStringGetTypeID()) return NULL;
    CFIndex max = CFStringGetMaximumSizeForEncoding(CFStringGetLength((CFStringRef)value), kCFStringEncodingUTF8) + 1;
    char *buf = (char *)malloc((size_t)max);
    if (!buf) return NULL;
    if (!CFStringGetCString((CFStringRef)value, buf, max, kCFStringEncodingUTF8)) {
        free(buf);
        return NULL;
    }
    return buf;
}

static bool pref_bool(CFStringRef key, bool fallback) {
    CFPropertyListRef v = copy_screencapture_pref(key);
    if (!v) return fallback;
    bool result = fallback;
    if (CFGetTypeID(v) == CFBooleanGetTypeID()) result = CFBooleanGetValue((CFBooleanRef)v);
    CFRelease(v);
    return result;
}

static bool screenshot_target_is_clipboard(void) {
    CFPropertyListRef v = copy_screencapture_pref(CFSTR("target"));
    bool clipboard = false;
    if (v && CFGetTypeID(v) == CFStringGetTypeID())
        clipboard = CFStringCompare((CFStringRef)v, CFSTR("clipboard"), 0) == kCFCompareEqualTo;
    if (v) CFRelease(v);
    return clipboard;
}

static bool build_screenshot_path(char *out, size_t outSize) {
    char *location = NULL;
    CFPropertyListRef loc = copy_screencapture_pref(CFSTR("location"));
    if (loc) {
        location = copy_pref_utf8(loc);
        CFRelease(loc);
    }
    char dir[PATH_MAX];
    if (location && location[0]) {
        const char *src = location;
        if (strncmp(src, "file://", 7) == 0) src += 7;
        if (src[0] == '~' && (src[1] == '/' || src[1] == '\0')) {
            const char *home = getenv("HOME");
            snprintf(dir, sizeof(dir), "%s%s", home ? home : "", src + 1);
        } else {
            snprintf(dir, sizeof(dir), "%s", src);
        }
    } else {
        const char *home = getenv("HOME");
        snprintf(dir, sizeof(dir), "%s/Desktop", home ? home : "");
    }
    free(location);

    char *name = NULL;
    CFPropertyListRef namePref = copy_screencapture_pref(CFSTR("name"));
    if (namePref) {
        name = copy_pref_utf8(namePref);
        CFRelease(namePref);
    }
    const char *prefix = (name && name[0]) ? name : "截屏";
    char *type = NULL;
    CFPropertyListRef typePref = copy_screencapture_pref(CFSTR("type"));
    if (typePref) {
        type = copy_pref_utf8(typePref);
        CFRelease(typePref);
    }
    const char *fmt = (type && type[0]) ? type : "png";
    bool includeDate = pref_bool(CFSTR("include-date"), true);

    char stem[512];
    time_t now = time(NULL);
    struct tm tmv;
    localtime_r(&now, &tmv);
    if (includeDate) {
        char date[64];
        strftime(date, sizeof(date), "%Y-%m-%d %H.%M.%S", &tmv);
        snprintf(stem, sizeof(stem), "%s %s", prefix, date);
    } else {
        snprintf(stem, sizeof(stem), "%s", prefix);
    }
    free(name);
    free(type);

    snprintf(out, outSize, "%s/%s.%s", dir, stem, fmt);
    for (int i = 2; i < 1000 && access(out, F_OK) == 0; i++) {
        snprintf(out, outSize, "%s/%s (%d).%s", dir, stem, i, fmt);
    }
    return true;
}

/* Event 1 (swapped): immediate full-screen capture equivalent to Shift-Command-3,
   respecting the system save-target/format/name preferences. */
static void take_full_screenshot(void) {
    bool clipboard = screenshot_target_is_clipboard();
    char path[PATH_MAX];
    char *argv[5];
    int argc = 0;
    argv[argc++] = "/usr/sbin/screencapture";
    if (clipboard) {
        argv[argc++] = "-c";
        logmsg("full-screenshot: capturing entire screen to clipboard");
    } else {
        if (!build_screenshot_path(path, sizeof(path))) {
            logmsg("full-screenshot: cannot build screenshot path");
            return;
        }
        argv[argc++] = path;
        logmsg("full-screenshot: capturing entire screen to %s", path);
    }
    argv[argc] = NULL;

    int status = 0;
    if (run_command(argv, &status) != 0) return;
    if (WIFEXITED(status) && WEXITSTATUS(status) == 0) {
        logmsg("full-screenshot: capture succeeded");
        return;
    }
    logmsg("full-screenshot: screencapture failed, status=%d", status);
    if (request_screen_recording_permission()) {
        logmsg("full-screenshot: permission newly granted; restarting daemon so TCC state is fresh; press again");
        exit(0);
    }
}

/* Event 2: toggle the Assistive Control on-screen keyboard. */
static pid_t find_assistive(uid_t *out_uid) {
    int n = proc_listallpids(NULL, 0);
    if (n <= 0) return -1;
    pid_t *pids = (pid_t *)malloc(sizeof(pid_t) * (size_t)(n + 64));
    if (!pids) return -1;
    n = proc_listallpids(pids, (int)(sizeof(pid_t) * (size_t)(n + 64)));
    pid_t found = -1;
    for (int i = 0; i < n; i++) {
        char path[PROC_PIDPATHINFO_MAXSIZE];
        int r = proc_pidpath(pids[i], path, sizeof(path));
        if (r > 0 && strstr(path, kAssistiveSuffix)) {
            found = pids[i];
            if (out_uid) {
                struct proc_bsdinfo bi;
                memset(&bi, 0, sizeof(bi));
                if (proc_pidinfo(found, PROC_PIDTBSDINFO, 0, &bi, sizeof(bi)) == sizeof(bi)) *out_uid = bi.pbi_uid;
                else *out_uid = (uid_t)-1;
            }
            break;
        }
    }
    free(pids);
    return found;
}

static void set_keyboard_pref(bool on) {
    CFPreferencesSetAppValue(CFSTR("virtualKeyboardOnOff"), on ? kCFBooleanTrue : kCFBooleanFalse,
                             CFSTR("com.apple.universalaccess"));
    CFPreferencesAppSynchronize(CFSTR("com.apple.universalaccess"));
}

static int run_launchctl_kickstart(void) {
    char domain[128];
    snprintf(domain, sizeof(domain), "gui/%u/com.apple.AssistiveControl", (unsigned)getuid());
    /* Do NOT pass -k: on this SIP-enabled system -k makes launchctl complain
       (exit 150) while plain kickstart starts the stopped service cleanly. */
    char *argv[] = { "/bin/launchctl", "kickstart", domain, NULL };
    int status = 0;
    if (run_command(argv, &status) != 0) return -1;
    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
        logmsg("keyboard: launchctl kickstart failed, status=%d", status);
        return -1;
    }
    return 0;
}

static int spawn_open_assistive(void) {
    char *argv[] = { "/usr/bin/open", "/System/Library/Input Methods/Assistive Control.app", NULL };
    int status = 0;
    if (run_command(argv, &status) != 0) return -1;
    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
        logmsg("keyboard: open Assistive Control failed, status=%d", status);
        return -1;
    }
    return 0;
}

static void toggle_keyboard(void) {
    long long t0 = monotonic_ms();
    uid_t uid = (uid_t)-1;
    pid_t p = find_assistive(&uid);
    if (p > 0 && uid == getuid()) {
        logmsg("keyboard: closing Assistive Control pid %d", (int)p);
        set_keyboard_pref(false);
        if (kill(p, SIGTERM) != 0 && errno != ESRCH) {
            logmsg("keyboard: SIGTERM pid %d failed: %s", (int)p, strerror(errno));
        }
        bool gone = false;
        for (int i = 0; i < 60; i++) {
            if (kill(p, 0) != 0 && errno == ESRCH) { gone = true; break; }
            usleep(5000);
        }
        if (!gone) {
            logmsg("keyboard: pid %d still alive after SIGTERM, sending SIGKILL", (int)p);
            kill(p, SIGKILL);
            for (int i = 0; i < 20; i++) {
                if (kill(p, 0) != 0 && errno == ESRCH) { gone = true; break; }
                usleep(5000);
            }
        }
        logmsg("keyboard: close result, gone=%d elapsed=%lldms", gone ? 1 : 0, monotonic_ms() - t0);
        return;
    }
    if (p > 0) {
        logmsg("keyboard: Assistive Control pid %d is owned by uid %u (not current user); not touching it", (int)p, (unsigned)uid);
        return;
    }
    logmsg("keyboard: opening Assistive Control");
    set_keyboard_pref(true);
    logmsg("keyboard: pref done +%lldms", monotonic_ms() - t0);
    if (run_launchctl_kickstart() != 0) {
        logmsg("keyboard: kickstart failed, trying open app");
        if (spawn_open_assistive() != 0) {
            logmsg("keyboard: all launch methods failed");
            return;
        }
    }
    logmsg("keyboard: kickstart done +%lldms", monotonic_ms() - t0);
    /* Poll for the process instead of sleeping a fixed 300 ms: the service
       usually appears in tens of milliseconds, and this shortens both the
       keyboard toggle and the time the daemon is blocked from other events. */
    pid_t p2 = -1;
    uid_t u2 = (uid_t)-1;
    for (int i = 0; i < 200; i++) {
        usleep(5000);
        u2 = (uid_t)-1;
        p2 = find_assistive(&u2);
        if (p2 > 0 && u2 == getuid()) break;
    }
    logmsg("keyboard: open result, pid=%d uid=%u elapsed=%lldms", (int)p2, (unsigned)u2, monotonic_ms() - t0);
}

/* Event 4: toggle mute.  UKE's Speaker device has no hardware mute property,
   so fall back to volume scalar 0 and restore the saved previous level. */
static AudioDeviceID default_output_device(void) {
    AudioObjectPropertyAddress addr = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    AudioDeviceID dev = kAudioObjectUnknown;
    UInt32 size = sizeof(dev);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &size, &dev) != noErr)
        return kAudioObjectUnknown;
    return dev;
}

static bool audio_get_u32(AudioDeviceID dev, AudioObjectPropertySelector sel, UInt32 *out) {
    AudioObjectPropertyAddress addr = { sel, kAudioDevicePropertyScopeOutput, kAudioObjectPropertyElementMain };
    UInt32 value = 0, size = sizeof(value);
    if (AudioObjectGetPropertyData(dev, &addr, 0, NULL, &size, &value) != noErr) return false;
    *out = value;
    return true;
}

static bool audio_set_u32(AudioDeviceID dev, AudioObjectPropertySelector sel, UInt32 value) {
    AudioObjectPropertyAddress addr = { sel, kAudioDevicePropertyScopeOutput, kAudioObjectPropertyElementMain };
    return AudioObjectSetPropertyData(dev, &addr, 0, NULL, sizeof(value), &value) == noErr;
}

static bool audio_has_mute(AudioDeviceID dev) {
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput, kAudioObjectPropertyElementMain
    };
    return AudioObjectHasProperty(dev, &addr);
}

static bool audio_get_volume(AudioDeviceID dev, Float32 *out) {
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput, kAudioObjectPropertyElementMain
    };
    Float32 value = 0;
    UInt32 size = sizeof(value);
    if (AudioObjectGetPropertyData(dev, &addr, 0, NULL, &size, &value) != noErr) return false;
    *out = value;
    return true;
}

static bool audio_set_volume(AudioDeviceID dev, Float32 value) {
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput, kAudioObjectPropertyElementMain
    };
    return AudioObjectSetPropertyData(dev, &addr, 0, NULL, sizeof(value), &value) == noErr;
}

static Float32 load_saved_volume(void) {
    Float32 saved = 0.5f;
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("savedVolume"), CFSTR("com.unixnu.uke.buttons"));
    if (v && CFGetTypeID(v) == CFNumberGetTypeID()) {
        double d = 0.5;
        if (CFNumberGetValue((CFNumberRef)v, kCFNumberDoubleType, &d)) saved = (Float32)d;
    }
    if (v) CFRelease(v);
    if (!(saved > 0.001f && saved <= 1.0f)) saved = 0.5f;
    return saved;
}

static void save_volume(Float32 value) {
    CFNumberRef num = CFNumberCreate(kCFAllocatorDefault, kCFNumberFloatType, &value);
    if (!num) return;
    CFPreferencesSetAppValue(CFSTR("savedVolume"), num, CFSTR("com.unixnu.uke.buttons"));
    CFPreferencesAppSynchronize(CFSTR("com.unixnu.uke.buttons"));
    CFRelease(num);
}

static void toggle_mute(void) {
    AudioDeviceID dev = default_output_device();
    if (dev == kAudioObjectUnknown) {
        logmsg("mute: no default output device");
        return;
    }
    if (audio_has_mute(dev)) {
        UInt32 muted = 0;
        if (!audio_get_u32(dev, kAudioDevicePropertyMute, &muted) ||
            !audio_set_u32(dev, kAudioDevicePropertyMute, muted ? 0 : 1)) {
            logmsg("mute: hardware mute property failed");
            return;
        }
        logmsg("mute: hardware mute -> %s", muted ? "off" : "on");
        return;
    }
    Float32 volume = 0;
    if (!audio_get_volume(dev, &volume)) {
        logmsg("mute: default output has neither mute nor volume scalar");
        return;
    }
    if (volume > 0.001f) {
        save_volume(volume);
        if (!audio_set_volume(dev, 0.0f)) {
            logmsg("mute: setting volume to 0 failed");
            return;
        }
        logmsg("mute: volume %.3f -> 0.000 (saved)", (double)volume);
    } else {
        Float32 saved = load_saved_volume();
        if (!audio_set_volume(dev, saved)) {
            logmsg("mute: restoring volume %.3f failed", (double)saved);
            return;
        }
        logmsg("mute: volume 0.000 -> %.3f (restored)", (double)saved);
    }
}

static void print_status(void) {
    int seq = -1, code = -1;
    if (read_sysctl_int("kern.uke_buttons_seq", &seq) != 0) seq = -1;
    if (read_sysctl_int("kern.uke_buttons_code", &code) != 0) code = -1;
    AudioDeviceID dev = default_output_device();
    Float32 vol = -1;
    bool muteSupported = false;
    if (dev != kAudioObjectUnknown) {
        audio_get_volume(dev, &vol);
        muteSupported = audio_has_mute(dev);
    }
    printf("seq=%d code=%d output=%u volume=%.3f muteSupported=%d\n",
           seq, code, (unsigned)dev, (double)vol, muteSupported ? 1 : 0);
}

static void handle_event(int code) {
    logmsg("event code=%d", code);
    switch (code) {
        case 1: take_full_screenshot(); break;
        case 2: toggle_keyboard(); break;
        case 3: take_screenshot_ui(); break;
        case 4: toggle_mute(); break;
        default: logmsg("event: unknown code %d", code); break;
    }
}

static void usage(void) {
    fprintf(stderr,
            "usage: UKEButtonsDaemon [--screenshot-ui|--full-screenshot|--toggle-keyboard|--toggle-mute|--status]\n");
}

int main(int argc, char **argv) {
    /* Button actions are user-interactive: keep both the daemon and the
       helpers it spawns out of background QoS / timer coalescing, which
       otherwise adds seconds to the first screenshot or keyboard toggle. */
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc > 1) {
        if (!strcmp(argv[1], "--toggle-keyboard")) { toggle_keyboard(); return 0; }
        if (!strcmp(argv[1], "--screenshot") || !strcmp(argv[1], "--screenshot-ui")) { take_screenshot_ui(); return 0; }
        if (!strcmp(argv[1], "--full-screenshot")) { take_full_screenshot(); return 0; }
        if (!strcmp(argv[1], "--toggle-mute")) { toggle_mute(); return 0; }
        if (!strcmp(argv[1], "--status")) { print_status(); return 0; }
        if (!strcmp(argv[1], "--help") || !strcmp(argv[1], "-h")) { usage(); return 0; }
        usage();
        return 2;
    }

    rotate_log_if_needed();
    int lock_fd = open(kLockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0644);
    if (lock_fd >= 0 && flock(lock_fd, LOCK_EX | LOCK_NB) == 0) {
        char pidbuf[32];
        int n = snprintf(pidbuf, sizeof(pidbuf), "%d\n", (int)getpid());
        if (n > 0 && ftruncate(lock_fd, 0) == 0) {
            if (write(lock_fd, pidbuf, (size_t)n) != n) { /* harmless */ }
        }
    } else {
        logmsg("another UKEButtonsDaemon instance already holds lock; exiting pid=%d", (int)getpid());
        if (lock_fd >= 0) close(lock_fd);
        return 0;
    }

    signal(SIGPIPE, SIG_IGN);
    logmsg("UKEButtonsDaemon start uid=%u pid=%d", (unsigned)getuid(), (int)getpid());

    int last_seq = 0;
    bool have_seq = false;
    bool warned_missing = false;
    for (;;) {
        int seq = 0, code = 0;
        if (read_sysctl_int("kern.uke_buttons_seq", &seq) != 0) {
            if (!warned_missing) {
                logmsg("kern.uke_buttons_seq not present yet; waiting for button kernel");
                warned_missing = true;
            }
            usleep(200000);
            continue;
        }
        if (warned_missing) {
            logmsg("kern.uke_buttons_seq available seq=%d", seq);
            warned_missing = false;
        }
        if (!have_seq) {
            last_seq = seq;
            have_seq = true;
            logmsg("initial event seq=%d (no replay)", seq);
        } else if (seq != last_seq) {
            last_seq = seq;
            if (read_sysctl_int("kern.uke_buttons_code", &code) == 0) handle_event(code);
            else logmsg("failed to read kern.uke_buttons_code");
        }
        usleep(kPollIntervalUs);
    }
    return 0;
}