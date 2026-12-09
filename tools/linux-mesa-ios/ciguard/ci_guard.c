/*
 * libs21ci (S21 Ultra p3s): CoreImage's OpenGL ES fallback answers "no context" instead of crashing.
 *
 * iOS 16's CoreImage makes a Metal context when there is a Metal device. Without one, -[CIContext initWithOptions:]
 * calls +[CIContext internalGLContextWithOptions:], which builds CI::GLContext on an EAGL context. Outside backboardd
 * (where libs21eagl answers) there is no OpenGL ES on this phone, so CI::GLContext::init() calls glDisable(GL_DEPTH_TEST)
 * through a zeroed dispatch table: pc 0. Logs 45 and 47: SpringBoard at pc 0x0, lr CoreImage+0x19c58c, from CoreUI's
 * styled images, after Bold Text was turned on; SpringBoard then died at every start and the Home Screen never came.
 *
 * The fault and the idea of the fix (that method answering nil: -initWithOptions: then returns nil and CoreUI's styled
 * image stays blank) are described by OneiOS (akshaynexus/oneios, MIT, docs/gpu.md 5.2, iOS 16.5, as a text fixup of the
 * shared cache). Nothing is copied from it: here it is an Objective-C method swap inside each app.
 *
 * The kernel (patch 0197) adds DYLD_INSERT_LIBRARIES=/usr/bin/libs21ci.dylib to apps and app extensions, never to
 * backboardd. They all link UIKit, so CoreImage is loaded and its classes known to objc before this constructor runs.
 * A CoreImage dlopen()ed later is not covered: dyld's add-image callbacks come before objc knows the new classes (CI run
 * 47251223005, host_test's later-load order), and objc's own load-image callbacks hold the lock method_setImplementation()
 * takes. Lines go to the kernel log through the GPU driver's log call ("user: S21CI: ..."); a sandboxed app that
 * may not open it just stays quiet.
 */
#include <objc/runtime.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifndef S21CI_HOST
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdbool.h>
#include <stdint.h>
#include <sys/sysctl.h>
#include <unistd.h>
#include <execinfo.h>
#include <dlfcn.h>
#include <dispatch/dispatch.h>
#endif

#define S21_LOG 5               /* SweetMali's log selector (shim/s21_iokit.h) */

static atomic_int swapped;
static atomic_int answered;

static void
say(const char *format, ...)
{
	char line[150];
	va_list ap;

	va_start(ap, format);
	vsnprintf(line, sizeof(line), format, ap);
	va_end(ap);
	fprintf(stderr, "%s\n", line);
#ifndef S21CI_HOST              /* the host test (build-ios-mesa.sh) links no IOKit, so nothing else is loaded with it */
	io_service_t svc;
	io_connect_t conn = IO_OBJECT_NULL;

	svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("SweetMali"));
	if (svc == IO_OBJECT_NULL) {
		return;
	}
	if (IOServiceOpen(svc, mach_task_self(), 0, &conn) == KERN_SUCCESS) {
		IOConnectCallMethod(conn, S21_LOG, NULL, 0, line, strlen(line), NULL, NULL, NULL, NULL);
		IOServiceClose(conn);
	}
	IOObjectRelease(svc);
#endif
}

/* +[CIContext internalGLContextWithOptions:] from now on */
static id
no_gl_context(id self, SEL cmd, id options)
{
	(void)self;
	(void)cmd;
	(void)options;
	if (atomic_fetch_add(&answered, 1) == 0) {
		say("S21CI: %s: CoreImage asked for its OpenGL ES fallback (no Metal): answered nil, no crash", getprogname());
	}
	return nil;
}

static void
swap(const char *when)
{
	Class c;
	Method m;

	if (atomic_load(&swapped) != 0 || (c = objc_getClass("CIContext")) == Nil) {
		return;
	}
	if (atomic_exchange(&swapped, 1) != 0) {
		return;
	}
	m = class_getClassMethod(c, sel_registerName("internalGLContextWithOptions:"));
	if (m == NULL) {
		say("S21CI: %s: CoreImage has no +internalGLContextWithOptions: (%s): nothing changed", getprogname(), when);
		return;
	}
	method_setImplementation(m, (IMP)no_gl_context);
	if (strcmp(getprogname(), "SpringBoard") == 0 || getenv("S21CI_SAY") != NULL) {
		say("S21CI: %s: CoreImage's OpenGL ES fallback answers nil (%s)", getprogname(), when);
	}
}

#ifndef S21CI_HOST
/* Diagnostic only: preserve the actual exception, do not fabricate a nil object. */
static atomic_uint poster_nil_reports;
static id (*poster_dict_orig)(id, SEL, const id *, const id *, uintptr_t);
static void (*poster_array_orig)(id, SEL, id, uintptr_t);

static bool poster_diag_enabled(void)
{
    const char *name = getprogname();
    return name && (!strcmp(name, "AegirPoster") || !strcmp(name, "PosterBoard"));
}

static bool poster_diag_report(const char *kind, uintptr_t index, uintptr_t count)
{
    if (atomic_fetch_add(&poster_nil_reports, 1) >= 2) return false;
    say("S21DIAG69: %s[%d] %s nil index=%lu count=%lu", getprogname(), getpid(), kind,
        (unsigned long)index, (unsigned long)count);
    void *stack[14];
    int n = backtrace(stack, (int)(sizeof(stack)/sizeof(stack[0])));
    for (int i = 2; i < n; i++) {
        Dl_info info = {0};
        if (dladdr(stack[i], &info) && info.dli_fname && info.dli_fbase) {
            const char *name = strrchr(info.dli_fname, '/');
            say("S21DIAG69: %s[%d] frame %d %.48s+0x%lx %.38s", getprogname(), getpid(),
                i, name ? name+1 : info.dli_fname,
                (unsigned long)((uintptr_t)stack[i] - (uintptr_t)info.dli_fbase),
                info.dli_sname ? info.dli_sname : "-");
        }
    }
    return true;
}

static id poster_dict(id self, SEL cmd, const id *objects, const id *keys, uintptr_t n)
{
    if (objects && keys && n > 0 && n <= 64) {
        bool has_nil = false;
        for (uintptr_t i = 0; i < n; i++) {
            if (!objects[i] || !keys[i]) {
                has_nil = true;
                if (poster_diag_report(!objects[i] ? "dictionary value" : "dictionary key", i, n)
                    && keys[i]) {
                    say("S21DIAG69: %s key class %.60s", getprogname(), object_getClassName(keys[i]));
                    /* Only literal dictionary keys, never user strings or values. */
                    for (uintptr_t k = 0; k < n && k < 8; k++) {
                        if (!keys[k] || strcmp(object_getClassName(keys[k]), "__NSCFConstantString"))
                            continue;
                        SEL sel = sel_registerName("UTF8String");
                        IMP imp = class_getMethodImplementation(object_getClass(keys[k]), sel);
                        const char *key = imp ? ((const char *(*)(id, SEL))imp)(keys[k], sel) : NULL;
                        if (key) say("S21DIAG71: %s key[%lu]=%.64s value=%s",
                            getprogname(), (unsigned long)k, key, objects[k] ? "present" : "nil");
                    }
                }
                break;
            }
        }
        /* S21PBD108: PosterBoard builds @{ kCARendererColorSpace, kCARendererMetalCommandQueue: nil,
         * kCARendererFlags } when Metal is absent and crashes with NSInvalidArgumentException (sig 6),
         * killing all poster extensions with sig 15. Strip the nil kCARendererMetalCommandQueue pair
         * so CARenderer falls back cleanly to non-Metal snapshotting. */
        if (has_nil && strcmp(getprogname(), "PosterBoard") == 0) {
            id f_objs[64], f_keys[64];
            uintptr_t fn = 0;
            bool stripped_mcq = false;
            SEL utf8 = sel_registerName("UTF8String");
            for (uintptr_t k = 0; k < n; k++) {
                if (objects[k] && keys[k]) {
                    f_objs[fn] = objects[k];
                    f_keys[fn] = keys[k];
                    fn++;
                } else if (!objects[k] && keys[k] &&
                           strcmp(object_getClassName(keys[k]), "__NSCFConstantString") == 0) {
                    IMP imp = class_getMethodImplementation(object_getClass(keys[k]), utf8);
                    const char *kn = imp ? ((const char *(*)(id, SEL))imp)(keys[k], utf8) : NULL;
                    if (kn && strcmp(kn, "kCARendererMetalCommandQueue") == 0) {
                        stripped_mcq = true;
                    }
                }
            }
            if (stripped_mcq) {
                static int strip_logged;
                if (strip_logged++ < 8) {
                    say("S21PBD108: PosterBoard stripped nil kCARendererMetalCommandQueue (%lu->%lu)",
                        (unsigned long)n, (unsigned long)fn);
                }
                return poster_dict_orig(self, cmd, f_objs, f_keys, fn);
            }
        }
    }
    return poster_dict_orig(self, cmd, objects, keys, n);
}

static void poster_array(id self, SEL cmd, id object, uintptr_t index)
{
    if (!object) (void)poster_diag_report("array insert", index, 0);
    poster_array_orig(self, cmd, object, index);
}

static bool poster_method_type(Method m, char result, unsigned nargs, const char *args)
{
    char enc[32];
    if (!m || method_getNumberOfArguments(m) != nargs) return false;
    method_getReturnType(m, enc, sizeof(enc));
    if (enc[0] != result) return false;
    for (unsigned i = 2; i < nargs; i++) {
        method_getArgumentType(m, i, enc, sizeof(enc));
        const char *p = enc;
        while (*p && strchr("rnNoORV", *p)) p++;
        if (*p != args[i-2]) return false;
    }
    return true;
}
static void poster_replace(Class c, Method m, IMP replacement)
{
    if (!class_addMethod(c, method_getName(m), replacement, method_getTypeEncoding(m)))
        method_setImplementation(m, replacement);
}
static void poster_diag_install(void)
{
    if (!poster_diag_enabled()) return;
    (void)dlopen("/System/Library/Frameworks/Foundation.framework/Foundation", RTLD_NOW | RTLD_LOCAL);
    Class d = objc_getClass("__NSPlaceholderDictionary");
    Class a = objc_getClass("__NSArrayM");
    Method dm = d ? class_getInstanceMethod(d, sel_registerName("initWithObjects:forKeys:count:")) : NULL;
    Method am = a ? class_getInstanceMethod(a, sel_registerName("insertObject:atIndex:")) : NULL;
    bool dict = poster_method_type(dm, '@', 5, "^^Q");
    bool array = poster_method_type(am, 'v', 4, "@Q");
    if (dict) {
        poster_dict_orig = (id (*)(id, SEL, const id *, const id *, uintptr_t))method_getImplementation(dm);
        poster_replace(d, dm, (IMP)poster_dict);
    }
    if (array) {
        poster_array_orig = (void (*)(id, SEL, id, uintptr_t))method_getImplementation(am);
        poster_replace(a, am, (IMP)poster_array);
    }
    say("S21DIAG69: %s[%d] dictionary=%d array=%d", getprogname(), getpid(), dict, array);
}
typedef struct {
    float minimum;
    float maximum;
    float preferred;
} s21_fps_range;

static void (*s21_orig_fluid_fps)(id, SEL, s21_fps_range, unsigned);
static void (*s21_orig_anim_fps)(id, SEL, s21_fps_range, unsigned);

static s21_fps_range s21_raise_fps(s21_fps_range r)
{
    if (r.maximum > 0.0f && r.maximum < 120.0f) {
        r.maximum = 120.0f;
        r.preferred = 120.0f;
    }
    return r;
}

static void s21_fluid_fps(id self, SEL cmd, s21_fps_range r, unsigned reason)
{
    s21_orig_fluid_fps(self, cmd, s21_raise_fps(r), reason);
}

static void s21_anim_fps(id self, SEL cmd, s21_fps_range r, unsigned reason)
{
    s21_orig_anim_fps(self, cmd, s21_raise_fps(r), reason);
}

static void s21_120hz_unlock(void)
{
    char args[1024] = "";
    size_t sz = sizeof(args) - 1;
    const char *at;
    if (sysctlbyname("kern.bootargs", args, &sz, NULL, 0) != 0) return;
    at = strstr(args, "sweet120=1");
    if (!at || (at != args && at[-1] != ' ')) return;

    /* 1. Unlock 120 Hz in apps via CADisableMinimumFrameDurationOnPhone */
    CFBundleRef bundle = CFBundleGetMainBundle();
    CFDictionaryRef info = bundle ? CFBundleGetInfoDictionary(bundle) : NULL;
    CFStringRef key = CFSTR("CADisableMinimumFrameDurationOnPhone");
    if (info && CFDictionaryGetValue(info, key) == NULL &&
        strcmp(object_getClassName((id)info), "__NSDictionaryM") == 0) {
        CFDictionarySetValue((CFMutableDictionaryRef)info, key, kCFBooleanTrue);
    }

    /* 2. Lift SpringBoard's 20-30 fps animation caps to 120 fps */
    if (strcmp(getprogname(), "SpringBoard") == 0) {
        SEL sel = sel_registerName("setFrameRateRange:highFrameRateReason:");
        Class cf = objc_getClass("SBFFluidBehaviorSettings");
        Class ca = objc_getClass("SBFAnimationSettings");
        Method mf = cf ? class_getInstanceMethod(cf, sel) : NULL;
        Method ma = ca ? class_getInstanceMethod(ca, sel) : NULL;
        if (mf) {
            s21_orig_fluid_fps = (void (*)(id, SEL, s21_fps_range, unsigned))method_getImplementation(mf);
            poster_replace(cf, mf, (IMP)s21_fluid_fps);
        }
        if (ma) {
            s21_orig_anim_fps = (void (*)(id, SEL, s21_fps_range, unsigned))method_getImplementation(ma);
            poster_replace(ca, ma, (IMP)s21_anim_fps);
        }
        say("S21FPS120: SpringBoard 120Hz unlock fluid=%d anim=%d", mf != NULL, ma != NULL);
    }
}

static unsigned long s21_trust_state_for_app(id self, SEL cmd, id app)
{
    (void)self; (void)cmd; (void)app;
    return 8UL; /* FBSApplicationTrustStateTrusted */
}

static unsigned long s21_trust_state_unauth(id self, SEL cmd)
{
    (void)self; (void)cmd;
    return 8UL;
}

static bool s21_sig_ver_supported(id self, SEL cmd)
{
    (void)self; (void)cmd;
    return true;
}

static void s21_app_trust_install(void)
{
    if (strcmp(getprogname(), "SpringBoard") != 0) return;
    if (objc_getClass("FBSApplicationTrustFacade") == NULL) {
        (void)dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices", RTLD_LAZY);
    }
    static const struct {
        const char *cls;
        const char *sel;
        IMP rep;
    } hooks[] = {
        { "FBSApplicationTrustFacade", "trustStateForApplication:", (IMP)s21_trust_state_for_app },
        { "FBSSignatureValidationService", "trustStateForApplication:", (IMP)s21_trust_state_for_app },
        { "FBSLegacySignatureValidationService", "trustStateForApplication:", (IMP)s21_trust_state_for_app },
        { "FBSApplicationInfo", "unauthoritativeTrustState", (IMP)s21_trust_state_unauth },
        { "FBSApplicationInfo", "isSignatureVersionSupported", (IMP)s21_sig_ver_supported },
    };
    int ok = 0;
    for (unsigned i = 0; i < sizeof(hooks) / sizeof(hooks[0]); i++) {
        Class c = objc_getClass(hooks[i].cls);
        Method m = c ? class_getInstanceMethod(c, sel_registerName(hooks[i].sel)) : NULL;
        if (m) {
            poster_replace(c, m, hooks[i].rep);
            ok++;
        }
    }
    say("S21TRUST102: SpringBoard app trust hooks=%d/5", ok);
}

#define S21_HAPTIC_PULSE 17     /* SweetMali kSMHapticPulse -> s21_cs40_pulse() (0235) */

static io_connect_t s21_hap_conn = IO_OBJECT_NULL;
static atomic_int s21_hap_init;
static atomic_int s21_hap_logged;

static void (*s21_orig_impact)(id, SEL);
static void (*s21_orig_impact_int)(id, SEL, double);
static void (*s21_orig_selection)(id, SEL);
static void (*s21_orig_notif)(id, SEL, long);
static void (*s21_orig_taptic)(id, SEL, int);
static void (*s21_orig_btn_start)(id, SEL);
static void (*s21_orig_btn_end)(id, SEL);

static void s21_fire_haptic(uint64_t dur_ms, uint64_t level_pct)
{
    if (atomic_load(&s21_hap_init) == 0 && atomic_exchange(&s21_hap_init, 1) == 0) {
        io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("SweetMali"));
        if (svc != IO_OBJECT_NULL) {
            io_connect_t c = IO_OBJECT_NULL;
            if (IOServiceOpen(svc, mach_task_self(), 0, &c) == KERN_SUCCESS) {
                s21_hap_conn = c;
            }
            IOObjectRelease(svc);
        }
    }
    if (s21_hap_conn != IO_OBJECT_NULL) {
        uint64_t in[2] = { dur_ms, level_pct };
        kern_return_t rc = IOConnectCallScalarMethod(s21_hap_conn, S21_HAPTIC_PULSE, in, 2, NULL, NULL);
        if (atomic_exchange(&s21_hap_logged, 1) == 0) {
            say("S21HAP110: %s first haptic pulse rc=0x%x", getprogname(), (unsigned)rc);
        }
    }
}

static void s21_impact_occurred(id self, SEL cmd)
{
    if (s21_orig_impact) s21_orig_impact(self, cmd);
    s21_fire_haptic(15, 75);
}

static void s21_impact_intensity(id self, SEL cmd, double intensity)
{
    if (s21_orig_impact_int) s21_orig_impact_int(self, cmd, intensity);
    if (intensity > 0.0) {
        uint64_t pct = (uint64_t)(intensity * 100.0);
        if (pct < 25) pct = 25;
        if (pct > 100) pct = 100;
        s21_fire_haptic(15, pct);
    }
}

static void s21_selection_changed(id self, SEL cmd)
{
    if (s21_orig_selection) s21_orig_selection(self, cmd);
    s21_fire_haptic(10, 45);
}

static void s21_notif_occurred(id self, SEL cmd, long type)
{
    if (s21_orig_notif) s21_orig_notif(self, cmd, type);
    s21_fire_haptic(22, 90);
}

static void s21_taptic_actuate(id self, SEL cmd, int feedback)
{
    if (s21_orig_taptic) s21_orig_taptic(self, cmd, feedback);
    s21_fire_haptic(14, 65);
}

static void s21_btn_start(id self, SEL cmd)
{
    if (s21_orig_btn_start) s21_orig_btn_start(self, cmd);
    s21_fire_haptic(10, 50);
}

static void s21_btn_end(id self, SEL cmd)
{
    if (s21_orig_btn_end) s21_orig_btn_end(self, cmd);
    s21_fire_haptic(12, 60);
}

static void s21_haptics_install(void)
{
    int ok = 0;
    Class ci = objc_getClass("UIImpactFeedbackGenerator");
    if (ci) {
        Method m1 = class_getInstanceMethod(ci, sel_registerName("impactOccurred"));
        if (m1) {
            s21_orig_impact = (void (*)(id, SEL))method_getImplementation(m1);
            poster_replace(ci, m1, (IMP)s21_impact_occurred);
            ok++;
        }
        Method m2 = class_getInstanceMethod(ci, sel_registerName("impactOccurredWithIntensity:"));
        if (m2) {
            s21_orig_impact_int = (void (*)(id, SEL, double))method_getImplementation(m2);
            poster_replace(ci, m2, (IMP)s21_impact_intensity);
            ok++;
        }
    }
    Class cs = objc_getClass("UISelectionFeedbackGenerator");
    if (cs) {
        Method m3 = class_getInstanceMethod(cs, sel_registerName("selectionChanged"));
        if (m3) {
            s21_orig_selection = (void (*)(id, SEL))method_getImplementation(m3);
            poster_replace(cs, m3, (IMP)s21_selection_changed);
            ok++;
        }
    }
    Class cn = objc_getClass("UINotificationFeedbackGenerator");
    if (cn) {
        Method m4 = class_getInstanceMethod(cn, sel_registerName("notificationOccurred:"));
        if (m4) {
            s21_orig_notif = (void (*)(id, SEL, long))method_getImplementation(m4);
            poster_replace(cn, m4, (IMP)s21_notif_occurred);
            ok++;
        }
    }
    Class ct = objc_getClass("UITapticEngine");
    if (ct) {
        Method m5 = class_getInstanceMethod(ct, sel_registerName("actuateFeedback:"));
        if (m5) {
            s21_orig_taptic = (void (*)(id, SEL, int))method_getImplementation(m5);
            poster_replace(ct, m5, (IMP)s21_taptic_actuate);
            ok++;
        }
    }
    Class cb = objc_getClass("_UIButtonFeedbackGenerator");
    if (cb) {
        Method m6 = class_getInstanceMethod(cb, sel_registerName("userInteractionStarted"));
        if (m6) {
            s21_orig_btn_start = (void (*)(id, SEL))method_getImplementation(m6);
            poster_replace(cb, m6, (IMP)s21_btn_start);
            ok++;
        }
        Method m7 = class_getInstanceMethod(cb, sel_registerName("userInteractionEnded"));
        if (m7) {
            s21_orig_btn_end = (void (*)(id, SEL))method_getImplementation(m7);
            poster_replace(cb, m7, (IMP)s21_btn_end);
            ok++;
        }
    }
    if (strcmp(getprogname(), "SpringBoard") == 0) {
        say("S21HAP110: SpringBoard UIKit haptics wired hooks=%d/7", ok);
    }
}

/* S21BT110: In-process com.apple.BlueTool XPC stub (MIT, adapted from z3sios bluetool_stub.c).
 * Kernel patch 0236 injects libs21ci.dylib into /usr/sbin/BlueTool when sweetbt>=2.
 * Taking over the Mach listener before main() prevents Apple's BlueTool from trying to
 * flash iPhone firmware onto the S21 Ultra's BCM4389 while answering bluetoothd's
 * RunBuiltinScript/RunCommand XPC requests cleanly with zero changes to /System/Library. */
typedef void *s21_xpc_object_t;
typedef s21_xpc_object_t s21_xpc_connection_t;
typedef const void *s21_xpc_type_t;
typedef void (^s21_xpc_handler_t)(s21_xpc_object_t);

static void s21_bluetool_stub_if_needed(void)
{
    const char *prog = getprogname();
    if (!prog || strcmp(prog, "BlueTool") != 0) return;

    s21_xpc_connection_t (*fn_create)(const char *, dispatch_queue_t, uint64_t) =
        dlsym(RTLD_DEFAULT, "xpc_connection_create_mach_service");
    void (*fn_set_handler)(s21_xpc_connection_t, s21_xpc_handler_t) =
        dlsym(RTLD_DEFAULT, "xpc_connection_set_event_handler");
    void (*fn_resume)(s21_xpc_connection_t) =
        dlsym(RTLD_DEFAULT, "xpc_connection_resume");
    void (*fn_send)(s21_xpc_connection_t, s21_xpc_object_t) =
        dlsym(RTLD_DEFAULT, "xpc_connection_send_message");
    s21_xpc_type_t (*fn_get_type)(s21_xpc_object_t) =
        dlsym(RTLD_DEFAULT, "xpc_get_type");
    s21_xpc_object_t (*fn_create_reply)(s21_xpc_object_t) =
        dlsym(RTLD_DEFAULT, "xpc_dictionary_create_reply");
    s21_xpc_object_t (*fn_get_val)(s21_xpc_object_t, const char *) =
        dlsym(RTLD_DEFAULT, "xpc_dictionary_get_value");
    const char *(*fn_get_str)(s21_xpc_object_t, const char *) =
        dlsym(RTLD_DEFAULT, "xpc_dictionary_get_string");
    s21_xpc_connection_t (*fn_get_remote)(s21_xpc_object_t) =
        dlsym(RTLD_DEFAULT, "xpc_dictionary_get_remote_connection");
    void (*fn_set_i64)(s21_xpc_object_t, const char *, int64_t) =
        dlsym(RTLD_DEFAULT, "xpc_dictionary_set_int64");
    void (*fn_set_str)(s21_xpc_object_t, const char *, const char *) =
        dlsym(RTLD_DEFAULT, "xpc_dictionary_set_string");
    s21_xpc_object_t (*fn_retain)(s21_xpc_object_t) =
        dlsym(RTLD_DEFAULT, "xpc_retain");
    void (*fn_release)(s21_xpc_object_t) =
        dlsym(RTLD_DEFAULT, "xpc_release");
    s21_xpc_type_t type_conn = dlsym(RTLD_DEFAULT, "_xpc_type_connection");
    s21_xpc_type_t type_dict = dlsym(RTLD_DEFAULT, "_xpc_type_dictionary");
    s21_xpc_type_t type_err  = dlsym(RTLD_DEFAULT, "_xpc_type_error");

    if (!fn_create || !fn_set_handler || !fn_resume || !fn_send || !fn_get_type ||
        !fn_create_reply || !fn_get_val || !fn_get_str || !fn_get_remote ||
        !fn_set_i64 || !fn_set_str || !fn_retain || !fn_release ||
        !type_conn || !type_dict || !type_err) {
        say("bt: S21BT110 BlueTool missing xpc symbols");
        return;
    }

    s21_xpc_connection_t listener = fn_create("com.apple.BlueTool",
        dispatch_get_main_queue(), 1ULL /* XPC_CONNECTION_MACH_SERVICE_LISTENER */);
    if (!listener) {
        say("bt: S21BT110 BlueTool mach listener failed");
        return;
    }
    fn_set_handler(listener, ^(s21_xpc_object_t peer) {
        if (fn_get_type(peer) != type_conn) return;
        fn_retain(peer);
        fn_set_handler(peer, ^(s21_xpc_object_t message) {
            s21_xpc_type_t mt = fn_get_type(message);
            if (mt == type_dict) {
                const char *id_str = fn_get_str(message, "kMsgId");
                s21_xpc_object_t args = fn_get_val(message, "kMsgArgs");
                const char *script = (args && fn_get_type(args) == type_dict)
                    ? fn_get_str(args, "script") : NULL;
                s21_xpc_object_t reply = fn_create_reply(message);
                say("bt: S21BT110 BlueTool %s%s%s -> ok",
                    id_str ? id_str : "(none)",
                    script ? " script=" : "", script ? script : "");
                if (reply) {
                    fn_set_i64(reply, "result", 0);
                    if (id_str && strcmp(id_str, "RunCommand") == 0) {
                        fn_set_str(reply, "output", "");
                    } else {
                        fn_set_i64(reply, "manufacturer", 15);
                        fn_set_str(reply, "firmware", "BCM4389C1 bcm4389C1_semco.hcd (kernel)");
                    }
                    fn_send(fn_get_remote(message), reply);
                    fn_release(reply);
                }
            } else if (mt == type_err) {
                fn_release(peer);
            }
        });
        fn_resume(peer);
    });
    fn_resume(listener);
    say("bt: S21BT110 BlueTool XPC stub active (pid=%d)", getpid());
    dispatch_main();
}
#endif

static void __attribute__((constructor))
install(void)
{
#ifndef S21CI_HOST
	s21_bluetool_stub_if_needed();
#endif
	swap("at start");
#ifndef S21CI_HOST
	poster_diag_install();
	s21_120hz_unlock();
	s21_app_trust_install();
	s21_haptics_install();
#endif
}

