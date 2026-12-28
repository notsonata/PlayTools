//
//  PlayLoader.m
//  PlayTools
//

#include <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdatomic.h>
#include <sys/sysctl.h>
#include <mach/mach.h>
#include <os/lock.h>
#include <os/proc.h>
#include <time.h>
#include <dirent.h>

#import "PlayLoader.h"
#import <PlayTools/PlayTools-Swift.h>
#import <sys/utsname.h>
#import "NSObject+Swizzle.h"
#import <dlfcn.h>

@import MachO;

// Get device model from playcover .plist
// With a null terminator
#define DEVICE_MODEL [[[PlaySettings shared] deviceModel] cStringUsingEncoding:NSUTF8StringEncoding]
#define OEM_ID [[[PlaySettings shared] oemID] cStringUsingEncoding:NSUTF8StringEncoding]
#define PLATFORM_IOS 2

// Define dyld_get_active_platform function for interpose
int dyld_get_active_platform(void);
int pt_dyld_get_active_platform(void) { return PLATFORM_IOS; }

// Change the machine output by uname to match expected output on iOS
static int pt_uname(struct utsname *uts) {
    uname(uts);
    strncpy(uts->machine, DEVICE_MODEL, sizeof(uts->machine) - 1);
    uts->machine[sizeof(uts->machine) - 1] = '\0';
    return 0;
}


// Copies a spoofed string the way the real sysctl does: a NULL buffer asks for the size, an exact-fit
// buffer is accepted, and a short buffer fails with -1/ENOMEM, nothing copied and the length set to 0.
static int pt_copy_sysctl_string(const char *value, void *buf, size_t *size) {
    size_t required = strlen(value) + 1;
    if (buf == NULL) {
        if (size != NULL) { *size = required; }
        return 0;
    }
    if (size == NULL) { errno = EINVAL; return -1; }
    if (*size < required) { *size = 0; errno = ENOMEM; return -1; }
    memcpy(buf, value, required);
    *size = required;
    return 0;
}

// Update output of sysctl for key values hw.machine, hw.product and hw.target to match iOS output
// This spoofs the device type to apps allowing us to report as any iOS device
static int pt_sysctl(int *name, u_int types, void *buf, size_t *size, void *arg0, size_t arg1) {
    if (name != NULL && types >= 2 && name[0] == CTL_HW && (name[1] == HW_MACHINE || name[1] == HW_PRODUCT)) {
        return pt_copy_sysctl_string(DEVICE_MODEL, buf, size);
    } else if (name != NULL && types >= 2 && name[0] == CTL_HW && (name[1] == HW_TARGET)) {
        return pt_copy_sysctl_string(OEM_ID, buf, size);
    }

    return sysctl(name, types, buf, size, arg0, arg1);
}

static int pt_sysctlbyname(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    if ((strcmp(name, "hw.machine") == 0) || (strcmp(name, "hw.product") == 0) || (strcmp(name, "hw.model") == 0)) {
        return pt_copy_sysctl_string(DEVICE_MODEL, oldp, oldlenp);
    } else if ((strcmp(name, "hw.target") == 0)) {
        return pt_copy_sysctl_string(OEM_ID, oldp, oldlenp);
    } else {
        return sysctlbyname(name, oldp, oldlenp, newp, newlen);
    }
}

// Interpose the functions create the wrapper
DYLD_INTERPOSE(pt_dyld_get_active_platform, dyld_get_active_platform)
DYLD_INTERPOSE(pt_uname, uname)
DYLD_INTERPOSE(pt_sysctlbyname, sysctlbyname)
DYLD_INTERPOSE(pt_sysctl, sysctl)

// Interpose Apple Keychain functions (SecItemCopyMatching, SecItemAdd, SecItemUpdate, SecItemDelete)
// This allows us to intercept keychain requests and return our own data

// Use the implementations from PlayKeychain
static OSStatus pt_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    OSStatus retval;
    if ([[PlaySettings shared] playChain]) {
        retval = [PlayKeychain copyMatching:(__bridge NSDictionary * _Nonnull)(query) result:result];
    } else {
        retval = SecItemCopyMatching(query, result);
    }
    if (result != NULL) {
        if ([[PlaySettings shared] playChainDebugging]) {
            [PlayKeychain debugLogger:[NSString stringWithFormat:@"SecItemCopyMatching: %@", query]];
            [PlayKeychain debugLogger:[NSString stringWithFormat:@"SecItemCopyMatching result: %@", *result]];
        }
    }
    return retval;
}

static OSStatus pt_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    OSStatus retval;
    if ([[PlaySettings shared] playChain]) {
        retval = [PlayKeychain add:(__bridge NSDictionary * _Nonnull)(attributes) result:result];
    } else {
        retval = SecItemAdd(attributes, result);
    }
    if (result != NULL) {
        if ([[PlaySettings shared] playChainDebugging]) {
            [PlayKeychain debugLogger: [NSString stringWithFormat:@"SecItemAdd: %@", attributes]];
            [PlayKeychain debugLogger: [NSString stringWithFormat:@"SecItemAdd result: %@", *result]];
        }
    }
    return retval;
}

static OSStatus pt_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
    OSStatus retval;
    if ([[PlaySettings shared] playChain]) {
        retval = [PlayKeychain update:(__bridge NSDictionary * _Nonnull)(query) attributesToUpdate:(__bridge NSDictionary * _Nonnull)(attributesToUpdate)];
    } else {
        retval = SecItemUpdate(query, attributesToUpdate);
    }
    if (attributesToUpdate != NULL) {
        if ([[PlaySettings shared] playChainDebugging]) {
            [PlayKeychain debugLogger: [NSString stringWithFormat:@"SecItemUpdate: %@", query]];
            [PlayKeychain debugLogger: [NSString stringWithFormat:@"SecItemUpdate attributesToUpdate: %@", attributesToUpdate]];
        }
    }
    return retval;

}

static OSStatus pt_SecItemDelete(CFDictionaryRef query) {
    OSStatus retval;
    if ([[PlaySettings shared] playChain]) {
        retval = [PlayKeychain delete:(__bridge NSDictionary * _Nonnull)(query)];
    } else {
        retval = SecItemDelete(query);
    }
    if ([[PlaySettings shared] playChainDebugging]) {
        [PlayKeychain debugLogger: [NSString stringWithFormat:@"SecItemDelete: %@", query]];
    }
    return retval;
}

static SecKeyRef pt_SecKeyCreateRandomKey(CFDictionaryRef parameters, CFErrorRef *error) {
    SecKeyRef result;
    if ([[PlaySettings shared] playChain]) {
        result = [PlayKeychain keyCreateRandomKey:(__bridge NSDictionary * _Nonnull)(parameters) error:error];
    } else {
        result = SecKeyCreateRandomKey(parameters, (void *)error);
    }
    
        if ([[PlaySettings shared] playChainDebugging]) {
            [PlayKeychain debugLogger: [NSString stringWithFormat:@"SecKeyCreateRandomKey: %@", parameters]];
            [PlayKeychain debugLogger: [NSString stringWithFormat:@"SecKeyCreateRandomKey result: %@", result]];
        }
    
    return result;
}

// Deprecated, but some apps might still use it.
static OSStatus pt_SecKeyGeneratePair(CFDictionaryRef parameters, SecKeyRef *publicKey, SecKeyRef *privateKey) {
    OSStatus retval;
    if ([[PlaySettings shared] playChain]) {
        retval = [PlayKeychain keyGeneratePair:(__bridge NSDictionary * _Nonnull)(parameters) publicKey:(void *)publicKey privateKey:(void *)privateKey];
    } else {
        retval = SecKeyGeneratePair(parameters, (void *)publicKey, (void *)privateKey);
    }
    
    if ([[PlaySettings shared] playChainDebugging]) {
        [PlayKeychain debugLogger: [NSString stringWithFormat:@"SecKeyGeneratePair: %@", parameters]];
        [PlayKeychain debugLogger: [NSString stringWithFormat:@"SecKeyGeneratePair public key result: %@", publicKey != NULL ? *publicKey : nil]];
        [PlayKeychain debugLogger: [NSString stringWithFormat:@"SecKeyGeneratePair private key result: %@", privateKey != NULL ? *privateKey : nil]];
    }
    
    return retval;
}

DYLD_INTERPOSE(pt_SecItemCopyMatching, SecItemCopyMatching)
DYLD_INTERPOSE(pt_SecItemAdd, SecItemAdd)
DYLD_INTERPOSE(pt_SecItemUpdate, SecItemUpdate)
DYLD_INTERPOSE(pt_SecItemDelete, SecItemDelete)
DYLD_INTERPOSE(pt_SecKeyCreateRandomKey, SecKeyCreateRandomKey)
DYLD_INTERPOSE(pt_SecKeyGeneratePair, SecKeyGeneratePair)

static uint8_t ue_status = 0;

// Unreal builds "//Users/<login>" and "<home>/Library/<home>" paths; both are built once at launch
// (ue_prepare_paths), so the file calls never look up the login or the home folder themselves.
static char UE_PATTERN[1024] = "//Users/";
static char UE_HOME[1024] = "";
static size_t ue_home_length = 0;
static _Atomic bool ue_paths_ready = false;

static void ue_prepare_paths(void) {
    getlogin_r(UE_PATTERN + 8, sizeof(UE_PATTERN) - 8);

    char const* home = NSHomeDirectory().fileSystemRepresentation;
    size_t length = home != NULL ? strlen(home) : 0;
    while (length > 1 && home[length - 1] == '/') { length--; }
    // "/" would match every path
    if (length > 1 && length < sizeof(UE_HOME)) {
        memcpy(UE_HOME, home, length);
        UE_HOME[length] = '\0';
        ue_home_length = length;
    }
    atomic_store_explicit(&ue_paths_ready, true, memory_order_release);
}

// Adapted from Mulg (https://github.com/k-war-meltdown/Mulg), AGPL-3.0
// Unreal sometimes appends an absolute path to Documents or Library without its leading slash, giving
// "<home>/Library/<home>/Documents/file". Keep the inner path, but only when what precedes the second
// copy of this app's own home is exactly <home> plus a standard writable folder, so that an unrelated
// path which merely contains the home path (a backup under <home>/Documents/Archive, say) is untouched.
static char const* ue_fix_nested_home(char const* path) {
    static char const* const folders[] = { "/Documents", "/Library", "/Library/Caches",
                                           "/Library/Application Support", "/tmp" };
    // Only a path inside this app's home can be a joined one; this also keeps the search below from
    // starting past the end of a shorter (or empty) path
    if (strncmp(path, UE_HOME, ue_home_length) != 0) {
        return path;
    }
    char const* base = path;
    char const* cursor = path;
    while ((cursor = strstr(cursor + 1, UE_HOME)) != NULL) {
        char boundary = cursor[ue_home_length];
        size_t prefix = (size_t)(cursor - base);
        if ((boundary != '/' && boundary != '\0') || prefix <= ue_home_length
            || strncmp(base, UE_HOME, ue_home_length) != 0) {
            continue;
        }
        for (size_t i = 0; i < sizeof(folders) / sizeof(*folders); i++) {
            if (prefix == ue_home_length + strlen(folders[i])
                && memcmp(base + ue_home_length, folders[i], prefix - ue_home_length) == 0) {
                base = cursor;
                break;
            }
        }
    }
    return base;
}

static char const* ue_fix_filename(char const* filename) {
    char const* p = filename;
    // The paths are only published (ue_prepare_paths) when the Unreal fix is on, so this flag alone
    // decides, and its acquire load makes the published UE_PATTERN and UE_HOME visible here
    if (p != NULL && atomic_load_explicit(&ue_paths_ready, memory_order_acquire)) {
        char const* last_p = p;
        while ((p = strstr(p, UE_PATTERN))) {
            last_p = ++p;
        }

        return ue_home_length != 0 ? ue_fix_nested_home(last_p) : last_p;
    }

    return p;
}

static int pt_open(char const* restrict filename, int oflag, ... ) {
    filename = ue_fix_filename(filename);

    // The mode is only there when O_CREAT is set, whatever other flags come with it
    if (oflag & O_CREAT) {
        int mod;
        va_list ap;
        va_start(ap, oflag);
        mod = va_arg(ap, int);
        va_end(ap);

        return open(filename, oflag, mod);
    }

    return open(filename, oflag);
}

static int pt_stat(char const* restrict path, struct stat* restrict buf) {
    return stat(ue_fix_filename(path), buf);
}

static int pt_access(char const* path, int mode) {
    return access(ue_fix_filename(path), mode);
}

static int pt_rename(char const* restrict old_name, char const* restrict new_name) {
    return rename(ue_fix_filename(old_name), ue_fix_filename(new_name));
}

static int pt_unlink(char const* path) {
    return unlink(ue_fix_filename(path));
}

// Unreal creates its save and cache folders with mkdir, so a joined path has to be fixed here as well
static int pt_mkdir(char const* path, mode_t mode) {
    return mkdir(ue_fix_filename(path), mode);
}

// A folder that mkdir created through the fixed path has to be found, listed and removed through it too
static int pt_lstat(char const* restrict path, struct stat* restrict buf) {
    return lstat(ue_fix_filename(path), buf);
}

static DIR* pt_opendir(char const* path) {
    return opendir(ue_fix_filename(path));
}

static int pt_rmdir(char const* path) {
    return rmdir(ue_fix_filename(path));
}

static NSMutableDictionary *thread_sleep_counters = nil;
static NSMutableDictionary *last_sleep_attempts = nil;
static dispatch_once_t thread_sleep_once;
static NSLock *thread_sleep_lock = nil;

static int pt_usleep(useconds_t time) {
    dispatch_once(&thread_sleep_once, ^{
        thread_sleep_counters = [NSMutableDictionary dictionary];
        last_sleep_attempts = [NSMutableDictionary dictionary];
        thread_sleep_lock = [[NSLock alloc] init];
        [thread_sleep_lock lock];
    });
    
    if ([[PlaySettings shared] blockSleepSpamming]) {
        int thread_id = pthread_mach_thread_np(pthread_self());
        NSNumber *threadKey = @(thread_id);

        BOOL exceeded_sleep_limit = NO;
        @synchronized (thread_sleep_counters) {
            int thread_sleep_counter = [thread_sleep_counters[threadKey] intValue];
            int last_sleep_attempt = [last_sleep_attempts[threadKey] intValue];

            if (time == 100000) {
                int timestamp = (int)[[NSDate date] timeIntervalSince1970];
                // If it sleeps too fast, increase counter
                if (timestamp - last_sleep_attempt < 2) {
                    thread_sleep_counter++;
                } else {
                    thread_sleep_counter = 1;
                }
                last_sleep_attempt = timestamp;
                thread_sleep_counters[threadKey] = @(thread_sleep_counter);
                last_sleep_attempts[threadKey] = @(last_sleep_attempt);
            }

            exceeded_sleep_limit = thread_sleep_counter > 100;
        }

        if (exceeded_sleep_limit) {
            // Stop this thread from spamming usleep calls
            NSLog(@"[PC] Thread %i exceeded usleep limit. Seem sus, stopping this "
                  @"thread FOREVER",
                  thread_id);
            
            [thread_sleep_lock lock];
            [thread_sleep_lock unlock];
            
            return 0;
        }
    }
    
    return usleep(time);
}


DYLD_INTERPOSE(pt_open, open)
DYLD_INTERPOSE(pt_stat, stat)
DYLD_INTERPOSE(pt_access, access)
DYLD_INTERPOSE(pt_rename, rename)
DYLD_INTERPOSE(pt_unlink, unlink)
DYLD_INTERPOSE(pt_mkdir, mkdir)
DYLD_INTERPOSE(pt_lstat, lstat)
DYLD_INTERPOSE(pt_opendir, opendir)
DYLD_INTERPOSE(pt_rmdir, rmdir)
DYLD_INTERPOSE(pt_usleep, usleep)

// iOS games running on the Mac get 0 from os_proc_available_memory, which some games read as "no memory left"
// and quit without a crash report. A real answer is passed through; a 0 is replaced by an estimate of the
// headroom: free memory, capped by what is left of physical memory after this process's footprint.
// Adapted from Mulg (https://github.com/k-war-meltdown/Mulg), AGPL-3.0
static size_t pt_measure_available_memory(void) {
    uint64_t physical = 0;
    size_t length = sizeof(physical);
    if (sysctlbyname("hw.memsize", &physical, &length, NULL, 0) != 0 || length != sizeof(physical) || physical == 0) {
        return 0;
    }
    uint64_t footprint = 0;
    task_vm_info_data_t task = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&task, &count) == KERN_SUCCESS
        && count >= TASK_VM_INFO_REV1_COUNT) {
        footprint = task.phys_footprint;
    }
    uint64_t headroom = 0;
    int level = 0;
    length = sizeof(level);
    vm_statistics64_data_t stats = {0};
    count = HOST_VM_INFO64_COUNT;
    mach_port_t host = mach_host_self();
    if (sysctlbyname("kern.memorystatus_level", &level, &length, NULL, 0) == 0
        && length == sizeof(level) && level >= 0 && level <= 100) {
        headroom = physical / 100 * (uint64_t)level;
    } else if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&stats, &count) == KERN_SUCCESS) {
        headroom = ((uint64_t)stats.free_count + stats.inactive_count) * vm_page_size;
    } else {
        headroom = physical > footprint ? physical - footprint : 0;
    }
    mach_port_deallocate(mach_task_self(), host);
    uint64_t left = physical > footprint ? physical - footprint : 0;
    return (size_t)(left < headroom ? left : headroom);
}

static os_unfair_lock pt_memory_lock = OS_UNFAIR_LOCK_INIT;
static uint64_t pt_memory_measured_at = 0;
static size_t pt_memory_available = 0;

// Both hooks are opt-in per game. The flags are read once in the constructor; until then they are off, so a
// call that arrives earlier passes straight through.
static _Atomic bool pt_report_available_memory = false;
static _Atomic bool pt_raise_render_priority = false;

static size_t pt_os_proc_available_memory(void) {
    size_t native = os_proc_available_memory();
    if (native != 0 || !atomic_load_explicit(&pt_report_available_memory, memory_order_relaxed)) {
        return native;
    }
    // Games poll this often; a reading stays good for a quarter of a second
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    os_unfair_lock_lock(&pt_memory_lock);
    if (pt_memory_measured_at == 0 || now - pt_memory_measured_at >= 250000000ULL) {
        pt_memory_available = pt_measure_available_memory();
        pt_memory_measured_at = now;
    }
    size_t available = pt_memory_available;
    os_unfair_lock_unlock(&pt_memory_lock);
    return available;
}

DYLD_INTERPOSE(pt_os_proc_available_memory, os_proc_available_memory)

// Render and worker threads of Unreal and Unity run at default priority on the Mac. Raise them when the game
// names the thread: render threads to user-interactive, workers to user-initiated, with the workers limited
// to (performance cores - 2) so they cannot crowd out the render threads. pthread_setname_np names the
// calling thread on Apple platforms, so the QoS applies to the right thread.
// Adapted from Mulg (https://github.com/k-war-meltdown/Mulg), AGPL-3.0
static pthread_key_t pt_worker_key;
static _Atomic bool pt_qos_ready = false;
static int pt_worker_budget = 0;
static _Atomic int pt_raised_workers = 0;

static void pt_release_worker(void *slot) {
    if (slot != NULL) {
        atomic_fetch_sub_explicit(&pt_raised_workers, 1, memory_order_relaxed);
    }
}

static void pt_prepare_thread_priorities(void) {
    // Cores in every performance level but the slowest; unreadable means no worker is raised
    int levels = 0;
    size_t length = sizeof(levels);
    int fast = 0;
    if (sysctlbyname("hw.nperflevels", &levels, &length, NULL, 0) == 0 && levels >= 2) {
        for (int level = 0; level < levels - 1; level++) {
            char key[48];
            snprintf(key, sizeof(key), "hw.perflevel%d.physicalcpu", level);
            int cores = 0;
            length = sizeof(cores);
            fast += sysctlbyname(key, &cores, &length, NULL, 0) == 0 && cores > 0 ? cores : 0;
        }
    }
    pt_worker_budget = fast > 2 ? fast - 2 : 0;
    if (pthread_key_create(&pt_worker_key, pt_release_worker) == 0) {
        atomic_store_explicit(&pt_qos_ready, true, memory_order_release);
    }
}

static bool pt_has_prefix(const char *name, const char *prefix) {
    return strncmp(name, prefix, strlen(prefix)) == 0;
}

static int pt_pthread_setname_np(const char *name) {
    int result = pthread_setname_np(name);
    if (result != 0 || name == NULL || !atomic_load_explicit(&pt_raise_render_priority, memory_order_relaxed)
        || !atomic_load_explicit(&pt_qos_ready, memory_order_acquire)) {
        return result;
    }
    // Render threads hand work to each other, so all of an engine's render threads are raised together
    static const char *const render[] = {"RenderThread", "RHIThread", "RHISubmissionThread",
                                         "UnityGfxDeviceWorker", "UnityMultiRenderingThread"};
    static const char *const worker[] = {"TaskGraphThreadHP", "TaskGraphThreadNP", "Job.Worker"};
    qos_class_t qos = QOS_CLASS_UNSPECIFIED;
    for (size_t i = 0; i < sizeof(render) / sizeof(*render); i++) {
        if (pt_has_prefix(name, render[i])) { qos = QOS_CLASS_USER_INTERACTIVE; }
    }
    for (size_t i = 0; i < sizeof(worker) / sizeof(*worker); i++) {
        if (pt_has_prefix(name, worker[i])) { qos = QOS_CLASS_USER_INITIATED; }
    }
    // Never lower a thread the game already raised
    qos_class_t current = qos_class_self();
    if (qos == QOS_CLASS_UNSPECIFIED || (current != QOS_CLASS_UNSPECIFIED && current >= qos)) {
        return result;
    }
    bool worker_slot = qos == QOS_CLASS_USER_INITIATED;
    if (worker_slot) {
        // Take a slot only while one is free: over the budget the worker keeps the game's own QoS
        int raised = atomic_load_explicit(&pt_raised_workers, memory_order_relaxed);
        do {
            if (raised >= pt_worker_budget) { return result; }
        } while (!atomic_compare_exchange_weak_explicit(&pt_raised_workers, &raised, raised + 1,
                                                        memory_order_relaxed, memory_order_relaxed));
        if (pthread_setspecific(pt_worker_key, (void *)1) != 0) {
            pt_release_worker((void *)1);
            return result;
        }
    }
    if (pthread_set_qos_class_self_np(qos, 0) != 0 && worker_slot) {
        pthread_setspecific(pt_worker_key, NULL);
        pt_release_worker((void *)1);
    }
    return result;
}

DYLD_INTERPOSE(pt_pthread_setname_np, pthread_setname_np)

@implementation PlayLoader

static void __attribute__((constructor)) initialize(void) {
    [PlayCover launch];
    
    if (ue_status == 0) {
        if (PlayInfo.isUnrealEngine) {
            ue_status = 2;
        }
    }
    
    if (ue_status == 2) {
        ue_prepare_paths();
        [PlayKeychain debugLogger: [NSString stringWithFormat:@"UnrealEngine Hooked"]];
    }

    if ([[PlaySettings shared] reportAvailableMemory]) {
        atomic_store_explicit(&pt_report_available_memory, true, memory_order_relaxed);
    }
    if ([[PlaySettings shared] raiseRenderThreadPriority]) {
        pt_prepare_thread_priorities();
        atomic_store_explicit(&pt_raise_render_priority, true, memory_order_relaxed);
    }

    if ([[PlaySettings shared] blockSleepSpamming]) {
        // Add an observer so we can unlock threads on app termination
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillTerminateNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification * _Nonnull note) {
            [thread_sleep_lock unlock];
        }];
    }
}

@end
