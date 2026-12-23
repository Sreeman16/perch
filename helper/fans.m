// perch-fans: a small root helper that can make the fans run faster than macOS asks, never slower,
// and keep the Mac awake with its lid closed.
// It listens on a socket, talks only to a copy of Perch with the right code signature, and hands the fans back
// to macOS when Perch stops asking, quits, or the chip gets very hot.
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <Security/Security.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <sys/stat.h>
#import <sys/ucred.h>
#import <poll.h>
#import <signal.h>
#import <spawn.h>
#import <sys/wait.h>
#import <fcntl.h>

typedef struct { UInt8 a, b, c, d; UInt16 e; } Vers;
typedef struct { UInt16 a, b; UInt32 c, d, e; } Limits;
typedef struct { UInt32 size, type; UInt8 attr; } Info;
typedef struct { UInt32 key; Vers v; Limits p; Info k; UInt8 result, status, cmd; UInt32 data32; UInt8 bytes[32]; } SMC;
_Static_assert(sizeof(SMC) == 80, "the hardware expects 80 bytes");
static io_connect_t port;

static BOOL call(SMC *i, SMC *o) { size_t n = sizeof(SMC); return IOConnectCallStructMethod(port, 2, i, sizeof(SMC), o, &n) == 0 && o->result == 0; }
static UInt32 code(const char *k) { return (UInt32)k[0] << 24 | (UInt32)k[1] << 16 | (UInt32)k[2] << 8 | (UInt32)k[3]; }
static BOOL info(UInt32 key, Info *out) { SMC i = {0}, o = {0}; i.key = key; i.cmd = 9; if (!call(&i, &o)) return NO; *out = o.k; return YES; }
static BOOL readKey(UInt32 key, void *v, UInt32 size) { Info f; if (!info(key, &f) || f.size != size) return NO; SMC i = {0}, o = {0}; i.key = key; i.k.size = size; i.cmd = 5; if (!call(&i, &o)) return NO; memcpy(v, o.bytes, size); return YES; }
static BOOL writeKey(const char *k, const void *v, UInt32 size) { Info f; if (!info(code(k), &f) || f.size != size) return NO; SMC i = {0}, o = {0}; i.key = code(k); i.k.size = size; i.cmd = 6; memcpy(i.bytes, v, size); return call(&i, &o); }
static int fans(void) { UInt8 n = 0; readKey(code("FNum"), &n, 1); return n > 4 ? 4 : n; }
static float speed(int f, const char *s) { char k[5] = {'F', (char)('0' + f), s[0], s[1], 0}; float v = 0; readKey(code(k), &v, 4); return v; }

static UInt32 *temps; static int tempCount;
static void findTemps(void) {
    UInt32 n = 0; if (!readKey(code("#KEY"), &n, 4)) return; n = CFSwapInt32BigToHost(n); if (n > 6000) n = 6000;
    temps = calloc(n ? n : 1, 4);
    for (UInt32 x = 0; x < n; x++) { SMC i = {0}, o = {0}; i.cmd = 8; i.data32 = x; if (!call(&i, &o)) continue; UInt32 k = o.key; if (k >> 24 != 'T' || ((k >> 16 & 255) != 'p' && (k >> 16 & 255) != 'e')) continue; Info f; if (info(k, &f) && f.type == code("flt ")) temps[tempCount++] = k; }
}
static float hottest(void) { float m = 0; for (int i = 0; i < tempCount; i++) { float v = 0; if (readKey(temps[i], &v, 4) && v > m && v < 130) m = v; } return m; }

/// How much of the range above the minimum to use. Heat raises it; nothing lowers it below what was asked.
static float share(float asked, float hot) { float floor = hot >= 90 ? 0.85 : hot >= 80 ? 0.55 : hot >= 70 ? 0.3 : 0; return fmaxf(fminf(fmaxf(asked, 0), 1), floor); }

static BOOL holding; static time_t renewed; static float asked;
static void release(void) {
    UInt8 z = 0;
    for (int f = 0; f < fans(); f++) { char k[5] = {'F', (char)('0' + f), 'M', 'd', 0}; writeKey(k, &z, 1); }
    writeKey("Ftst", &z, 1); holding = NO;
}
static BOOL apply(void) {
    float hot = hottest(); if (!tempCount || hot >= 100) { release(); return NO; } // without a reading, macOS stays in charge
    for (int f = 0; f < fans(); f++) {
        char k[5] = {'F', (char)('0' + f), 'M', 'd', 0}; UInt8 on = 1, now = 0; readKey(code(k), &now, 1);
        if (now != 1 && !writeKey(k, &on, 1)) {
            // Newer chips refuse until test mode is on, and then take a few seconds.
            writeKey("Ftst", &on, 1); BOOL ok = NO;
            for (int t = 0; t < 60 && !ok; t++) { usleep(100000); ok = writeKey(k, &on, 1); }
            if (!ok) { release(); return NO; }
        }
        float lo = speed(f, "Mn"), hi = speed(f, "Mx"); if (lo <= 0 || hi <= lo) { release(); return NO; }
        float v = lo + (hi - lo) * share(asked, hot); k[2] = 'T'; k[3] = 'g';
        if (!writeKey(k, &v, 4)) { release(); return NO; }
    }
    holding = YES; return YES;
}
/// A small file remembers that this helper turned sleep off, so even after a crash only its own change is undone.
static const char *mark = "/var/db/local.perch.lid"; static BOOL lid; static time_t lidRenewed;
static BOOL stayAwake(BOOL on) {
    if (on == lid && (on || access(mark, F_OK))) return YES;
    if (on) { int f = open(mark, O_CREAT | O_WRONLY | O_NOFOLLOW, 0600); if (f < 0) return NO; close(f); }
    pid_t p; char *a[] = {"/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0", NULL}, *e[] = {NULL}; int s = 1;
    BOOL ok = posix_spawn(&p, a[0], NULL, NULL, a, e) == 0 && waitpid(p, &s, 0) == p && s == 0;
    if (ok) lid = on; if (!lid && (ok || on)) unlink(mark);
    return ok;
}
static void bye(int s) { release(); stayAwake(NO); _exit(0); }

static BOOL trusted(int fd, SecRequirementRef r) {
    audit_token_t t; socklen_t n = sizeof t; if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &t, &n)) return NO;
    SecCodeRef c = NULL; NSDictionary *a = @{(__bridge id)kSecGuestAttributeAudit: [NSData dataWithBytes:&t length:sizeof t]};
    BOOL ok = SecCodeCopyGuestWithAttributes(NULL, (__bridge CFDictionaryRef)a, 0, &c) == 0 && SecCodeCheckValidity(c, 0, r) == 0;
    if (c) CFRelease(c);
    return ok;
}
int main(int argc, char **argv) { @autoreleasepool {
    if (IOServiceOpen(IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC")), mach_task_self(), 0, &port)) return 1;
    findTemps();
    if (argc == 2 && !strcmp(argv[1], "--check")) { // changes nothing
        printf("%d %d %.1f %.2f %.2f %.2f %.2f\n", fans(), tempCount, hottest(), share(0.1, 50), share(0.1, 85), share(1, 50), share(0.9, 85)); return 0;
    }
    if (geteuid() != 0) return 2;
    NSString *text = [NSString stringWithContentsOfFile:@"/Library/PrivilegedHelperTools/local.perch.fans.requirement" encoding:NSUTF8StringEncoding error:nil];
    SecRequirementRef r = NULL; if (!text || SecRequirementCreateWithString((__bridge CFStringRef)[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet], 0, &r)) return 3;
    release(); stayAwake(NO); signal(SIGTERM, bye); signal(SIGINT, bye); signal(SIGPIPE, SIG_IGN);
    const char *path = "/var/run/local.perch.fans.sock"; struct sockaddr_un a = {.sun_family = AF_UNIX}; strlcpy(a.sun_path, path, sizeof a.sun_path); unlink(path);
    int l = socket(AF_UNIX, SOCK_STREAM, 0); if (bind(l, (struct sockaddr *)&a, sizeof a) || chmod(path, 0666) || listen(l, 4)) return 4;
    for (;;) { @autoreleasepool {
        struct pollfd p = {l, POLLIN, 0}; int n = poll(&p, 1, holding || lid ? 2000 : -1);
        if (n > 0) {
            int fd = accept(l, NULL, NULL); if (fd < 0) continue;
            struct timeval t = {2, 0}; setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t);
            char b[32] = {0}; const char *say = "no\n";
            if (trusted(fd, r) && read(fd, b, 31) > 0) {
                float v; if (!strncmp(b, "auto", 4)) { release(); say = "ok\n"; }
                else if (!strncmp(b, "lid 1", 5)) { float hot = hottest(); lidRenewed = time(NULL); say = tempCount && hot < 95 && stayAwake(YES) ? "ok\n" : "no\n"; }
                else if (!strncmp(b, "lid 0", 5)) say = stayAwake(NO) ? "ok\n" : "no\n";
                else if (sscanf(b, "hold %f", &v) == 1 && v >= 0 && v <= 1) { asked = v; renewed = time(NULL); say = apply() ? "ok\n" : "no\n"; }
            }
            write(fd, say, strlen(say)); close(fd);
        }
        if (lid && (time(NULL) - lidRenewed > 15 || hottest() >= 95)) stayAwake(NO);
        if (holding) { if (time(NULL) - renewed > 15) release(); else if (n == 0) apply(); }
    } }
} }
