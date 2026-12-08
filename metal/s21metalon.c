/*
 * libs21metalon: Metal for the processes the kernel inserts this library into, and no others.
 *
 * Metal finds its driver through two properties of the IOAcceleratorES service, MetalPluginName
 * and MetalPluginClassName. Published for every process (SweetMali's sweetmetal=1), every Metal
 * client in the system would load the driver -- Jesvi-iOS measured that as mediaserverd aborting
 * at every start. With sweetmetal=2 the kernel publishes the service WITHOUT them, and this
 * library answers them inside one process only, by interposing the three IORegistry reads Metal
 * makes. Which processes get it is the kernel's choice (bsd/dev/s21_eagl.c, boot-arg s21metal=1).
 *
 * The driver is Jesvi-iOS's RedwoodMetal (metal/redwood, MIT), as a bundle in /usr/bin: Metal
 * builds /System/Library/Extensions/<name>.bundle, so the name climbs out of there.
 *
 * After Jesvi-iOS's tools/maps/apple-maps-metalon.c (MIT, commit 1b184e5), which hooks with
 * Substrate's MSHookFunction; here dyld's own __interpose section does it, with nothing else
 * loaded. Ours, MIT.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach.h>
#include <dlfcn.h>
#include <stdbool.h>
#include <stdint.h>
#include <unistd.h>

#include <IOKit/IOKitLib.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include "s21poster_sdr.h"

#define S21_BUNDLE_EXEC "/usr/bin/RedwoodMetal.bundle/RedwoodMetal"
#define S21_PLUGIN_NAME CFSTR("../../../../usr/bin/RedwoodMetal")
#define S21_PLUGIN_CLASS CFSTR("RedwoodMetalDevice")

static int s21_have = -1;

static bool
have_driver(void)
{
	if (s21_have < 0)
		s21_have = access(S21_BUNDLE_EXEC, R_OK) == 0;
	return s21_have == 1;
}

static bool
is_accel(io_registry_entry_t e)
{
	return IOObjectConformsTo(e, "IOAcceleratorES") || IOObjectConformsTo(e, "IOAccelerator");
}

static CFTypeRef
answer(CFStringRef key)
{
	if (key == NULL || CFGetTypeID(key) != CFStringGetTypeID() || !have_driver())
		return NULL;
	if (CFEqual(key, CFSTR("MetalPluginName")))
		return CFRetain(S21_PLUGIN_NAME);
	if (CFEqual(key, CFSTR("MetalPluginClassName")))
		return CFRetain(S21_PLUGIN_CLASS);
	return NULL;
}

static CFTypeRef
s21_create(io_registry_entry_t e, CFStringRef key, CFAllocatorRef a, IOOptionBits o)
{
	CFTypeRef r = IORegistryEntryCreateCFProperty(e, key, a, o);
	if (r == NULL && is_accel(e))
		r = answer(key);
	return r;
}

static CFTypeRef
s21_search(io_registry_entry_t e, const io_name_t plane, CFStringRef key, CFAllocatorRef a, IOOptionBits o)
{
	CFTypeRef r = IORegistryEntrySearchCFProperty(e, plane, key, a, o);
	if (r == NULL && is_accel(e))
		r = answer(key);
	return r;
}

static kern_return_t
s21_props(io_registry_entry_t e, CFMutableDictionaryRef *p, CFAllocatorRef a, IOOptionBits o)
{
	kern_return_t k = IORegistryEntryCreateCFProperties(e, p, a, o);
	if (k == KERN_SUCCESS && p != NULL && *p != NULL && is_accel(e) && have_driver()) {
		if (!CFDictionaryContainsKey(*p, CFSTR("MetalPluginName")))
			CFDictionarySetValue(*p, CFSTR("MetalPluginName"), S21_PLUGIN_NAME);
		if (!CFDictionaryContainsKey(*p, CFSTR("MetalPluginClassName")))
			CFDictionarySetValue(*p, CFSTR("MetalPluginClassName"), S21_PLUGIN_CLASS);
	}
	return k;
}

#define S21_INTERPOSE(replacement, replacee)                                                       \
	__attribute__((used)) static const struct {                                                \
		const void *r;                                                                     \
		const void *e;                                                                     \
	} s21_interpose_##replacee __attribute__((section("__DATA,__interpose"))) = {             \
		(const void *)(uintptr_t)&replacement, (const void *)(uintptr_t)&replacee          \
	}

S21_INTERPOSE(s21_create, IORegistryEntryCreateCFProperty);
S21_INTERPOSE(s21_search, IORegistryEntrySearchCFProperty);
S21_INTERPOSE(s21_props, IORegistryEntryCreateCFProperties);

/* Kit 68: log 72 reaches RedwoodMetal, then Aegir aborts with CAMetalLayerInvalid
 * (unsupported extended range format). Restrict SDR layer adaptation to Aegir.
 * Keep the original layer implementation and ABI; do not lie about Metal families. */
static atomic_uint sdr_messages;
static void (*original_format)(id, SEL, uintptr_t);
static void (*original_edr)(id, SEL, BOOL);
static id (*original_drawable)(id, SEL);

typedef struct {
    double width;
    double height;
} s21_cgsize_t;

static atomic_uint aeg88_messages;
static atomic_uint aeg88_qv_inited;
static atomic_uint aeg88_size_n;
static atomic_uint aeg88_pwt_n;
static atomic_uint aeg88_disp_n;
static atomic_uint aeg88_paused_n;
static atomic_uint aeg88_rs1_n;
static atomic_uint aeg88_rs2_n;
static atomic_uint aeg88_rs3_n;
static atomic_uint aeg88_dchk_n;
static atomic_uint aeg88_prep_n;
static atomic_uint aeg88_disc_n;

static void (*orig_set_size)(id, SEL, s21_cgsize_t);
static void (*orig_set_pwt)(id, SEL, BOOL);
static void (*orig_layer_disp)(id, SEL);
static void (*orig_set_paused)(id, SEL, BOOL);
static BOOL (*orig_rs1)(id, SEL, BOOL);
static BOOL (*orig_rs2)(id, SEL, BOOL, id);
static BOOL (*orig_rs3)(id, SEL, BOOL, id, id);
static BOOL (*orig_dchk)(id, SEL, BOOL);
static BOOL (*orig_prep)(id, SEL, double, id, BOOL, id);
static void (*orig_disc)(id, SEL);

static io_connect_t aeg88_conn = IO_OBJECT_NULL;
static atomic_int aeg88_conn_tried;

static void aeg88_log(const char *format, ...)
{
    if (atomic_fetch_add(&aeg88_messages, 1) >= 48) return;
    char body[120];
    va_list args;
    va_start(args, format);
    vsnprintf(body, sizeof(body), format, args);
    va_end(args);
    char line[150];
    snprintf(line, sizeof(line), "S21AEG88[%d]: %s", (int)getpid(), body);
    fprintf(stderr, "%s\n", line);
    if (aeg88_conn == IO_OBJECT_NULL && atomic_exchange(&aeg88_conn_tried, 1) == 0) {
        io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("SweetMali"));
        if (service) {
            io_connect_t c = IO_OBJECT_NULL;
            if (IOServiceOpen(service, mach_task_self(), 0, &c) == KERN_SUCCESS)
                aeg88_conn = c;
            IOObjectRelease(service);
        }
    }
    if (aeg88_conn != IO_OBJECT_NULL)
        IOConnectCallMethod(aeg88_conn, 5, NULL, 0, line, strlen(line), NULL, NULL, NULL, NULL);
}

static void sdr_log(const char *format, ...)
{
    if (atomic_fetch_add(&sdr_messages, 1) >= 24) return;
    char line[150];
    va_list args;
    va_start(args, format);
    vsnprintf(line, sizeof(line), format, args);
    va_end(args);
    fprintf(stderr, "%s\n", line);
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("SweetMali"));
    if (!service) return;
    io_connect_t connection = IO_OBJECT_NULL;
    if (IOServiceOpen(service, mach_task_self(), 0, &connection) == KERN_SUCCESS) {
        IOConnectCallMethod(connection, 5, NULL, 0, line, strlen(line), NULL, NULL, NULL, NULL);
        IOServiceClose(connection);
    }
    IOObjectRelease(service);
}

static Method sdr_method(Class c, const char *name, char ret, const char *arg);
static void sdr_replace(Class c, Method m, IMP replacement);

static Method aeg88_method_n(Class c, const char *name, const char *ret_chars, unsigned nargs,
                             const char *a2, const char *a3, const char *a4, const char *a5)
{
    Method m = class_getInstanceMethod(c, sel_registerName(name));
    if (!m || method_getNumberOfArguments(m) != nargs) return NULL;
    char enc[64];
    method_getReturnType(m, enc, sizeof(enc));
    if (!enc[0] || !strchr(ret_chars, enc[0])) return NULL;
    const char *checks[4] = { a2, a3, a4, a5 };
    for (unsigned i = 0; i < 4 && (i + 2) < nargs; i++) {
        if (!checks[i]) continue;
        method_getArgumentType(m, i + 2, enc, sizeof(enc));
        if (!enc[0] || !strchr(checks[i], enc[0])) return NULL;
    }
    return m;
}

static _Thread_local int aeg88_in_kick;

static void aeg88_set_size(id layer, SEL cmd, s21_cgsize_t sz)
{
    if (aeg88_in_kick && sz.width > 512.0 && sz.height > 512.0) {
        sz.width = (double)((int)(sz.width / 3.0 + 0.5));
        sz.height = (double)((int)(sz.height / 3.0 + 0.5));
    }
    if (atomic_fetch_add(&aeg88_size_n, 1) < 10)
        aeg88_log("layer=%04lx size=%.0fx%.0f", (unsigned long)((uintptr_t)layer & 0xffff), sz.width, sz.height);
    orig_set_size(layer, cmd, sz);
}

static void aeg88_set_pwt(id layer, SEL cmd, BOOL pwt)
{
    if (atomic_fetch_add(&aeg88_pwt_n, 1) < 6)
        aeg88_log("layer=%04lx pwt=%d", (unsigned long)((uintptr_t)layer & 0xffff), (int)pwt);
    orig_set_pwt(layer, cmd, pwt);
}

static void aeg88_layer_disp(id layer, SEL cmd)
{
    if (atomic_fetch_add(&aeg88_disp_n, 1) < 6)
        aeg88_log("layer=%04lx display", (unsigned long)((uintptr_t)layer & 0xffff));
    orig_layer_disp(layer, cmd);
}

static void (*orig_layout)(id, SEL);
static void (*orig_move_win)(id, SEL);
static void (*orig_add_quad)(id, SEL, id);
static int aeg88_have_aq;
static atomic_uint aeg88_kick_log_n;
static atomic_uint aeg88_kick_n;
static pthread_mutex_t aeg88_mu = PTHREAD_MUTEX_INITIALIZER;

struct aeg88_qv_state {
    void *qv;
    int paused;
    int quads;
    int kicked;
};
static struct aeg88_qv_state aeg88_qvs[32];

static struct aeg88_qv_state *aeg88_slot_locked(id qv)
{
    void *p = (void *)qv;
    for (int i = 0; i < 32; i++) {
        if (aeg88_qvs[i].qv == p) return &aeg88_qvs[i];
    }
    for (int i = 0; i < 32; i++) {
        if (aeg88_qvs[i].qv == NULL) {
            aeg88_qvs[i].qv = p;
            aeg88_qvs[i].paused = 0;
            aeg88_qvs[i].quads = 0;
            aeg88_qvs[i].kicked = 0;
            return &aeg88_qvs[i];
        }
    }
    return NULL;
}

static void aeg88_try_kick(id qv, const char *why)
{
    if (aeg88_in_kick || orig_rs2 == NULL) return;
    int paused = 0, quads = 0, kicked = 0;
    pthread_mutex_lock(&aeg88_mu);
    struct aeg88_qv_state *st = aeg88_slot_locked(qv);
    if (st) {
        paused = st->paused;
        quads = st->quads;
        kicked = st->kicked;
    }
    pthread_mutex_unlock(&aeg88_mu);
    if (!paused || kicked) return;
    id win = ((id (*)(id, SEL))objc_msgSend)(qv, sel_registerName("window"));
    if (atomic_fetch_add(&aeg88_kick_log_n, 1) < 16)
        aeg88_log("qv=%04lx %s win=%d q=%d", (unsigned long)((uintptr_t)qv & 0xffff), why, win != NULL, quads);
    if (win == NULL) return;
    if (aeg88_have_aq && quads <= 0) return;
    if (atomic_fetch_add(&aeg88_kick_n, 1) >= 24) return;
    aeg88_in_kick = 1;
    BOOL ok = orig_rs2(qv, sel_registerName("renderSynchronouslyWithImageQueueDiscard:inGroup:"), YES, NULL);
    aeg88_in_kick = 0;
    aeg88_log("qv=%04lx kick(%s,q=%d)=%d", (unsigned long)((uintptr_t)qv & 0xffff), why, quads, (int)ok);
    if (ok) {
        pthread_mutex_lock(&aeg88_mu);
        st = aeg88_slot_locked(qv);
        if (st) st->kicked = 1;
        pthread_mutex_unlock(&aeg88_mu);
    }
}

static void aeg88_set_paused(id qv, SEL cmd, BOOL paused)
{
    pthread_mutex_lock(&aeg88_mu);
    struct aeg88_qv_state *st = aeg88_slot_locked(qv);
    if (st) {
        st->paused = paused ? 1 : 0;
        if (!paused) st->kicked = 1;
    }
    pthread_mutex_unlock(&aeg88_mu);
    if (atomic_fetch_add(&aeg88_paused_n, 1) < 10)
        aeg88_log("qv=%04lx paused=%d", (unsigned long)((uintptr_t)qv & 0xffff), (int)paused);
    orig_set_paused(qv, cmd, paused);
}

static void aeg88_layout(id qv, SEL cmd)
{
    orig_layout(qv, cmd);
    aeg88_try_kick(qv, "lo");
}

static void aeg88_move_win(id qv, SEL cmd)
{
    orig_move_win(qv, cmd);
    aeg88_try_kick(qv, "mw");
}

static void aeg88_add_quad(id qv, SEL cmd, id quad)
{
    orig_add_quad(qv, cmd, quad);
    pthread_mutex_lock(&aeg88_mu);
    struct aeg88_qv_state *st = aeg88_slot_locked(qv);
    if (st) st->quads++;
    pthread_mutex_unlock(&aeg88_mu);
    aeg88_try_kick(qv, "aq");
}

static BOOL aeg88_rs1(id qv, SEL cmd, BOOL discard)
{
    BOOL r = orig_rs1(qv, cmd, discard);
    if (atomic_fetch_add(&aeg88_rs1_n, 1) < 8)
        aeg88_log("qv=%04lx rs1(%d)=%d", (unsigned long)((uintptr_t)qv & 0xffff), (int)discard, (int)r);
    return r;
}

static BOOL aeg88_rs2(id qv, SEL cmd, BOOL discard, id grp)
{
    BOOL r = orig_rs2(qv, cmd, discard, grp);
    if (atomic_fetch_add(&aeg88_rs2_n, 1) < 8)
        aeg88_log("qv=%04lx rs2(%d,g=%d)=%d", (unsigned long)((uintptr_t)qv & 0xffff), (int)discard, grp != NULL, (int)r);
    return r;
}

static BOOL aeg88_rs3(id qv, SEL cmd, BOOL discard, id grp, id blk)
{
    BOOL r = orig_rs3(qv, cmd, discard, grp, blk);
    if (atomic_fetch_add(&aeg88_rs3_n, 1) < 8)
        aeg88_log("qv=%04lx rs3(%d,g=%d,b=%d)=%d", (unsigned long)((uintptr_t)qv & 0xffff), (int)discard, grp != NULL, blk != NULL, (int)r);
    return r;
}

static BOOL aeg88_dchk(id qv, SEL cmd, BOOL check)
{
    BOOL r = orig_dchk(qv, cmd, check);
    if (atomic_fetch_add(&aeg88_dchk_n, 1) < 8)
        aeg88_log("qv=%04lx dchk(%d)=%d", (unsigned long)((uintptr_t)qv & 0xffff), (int)check, (int)r);
    return r;
}

static BOOL aeg88_prep(id qv, SEL cmd, double t, id grp, BOOL check, id blk)
{
    BOOL r = orig_prep(qv, cmd, t, grp, check, blk);
    if (atomic_fetch_add(&aeg88_prep_n, 1) < 8)
        aeg88_log("qv=%04lx prep(t=%.1f,chk=%d)=%d", (unsigned long)((uintptr_t)qv & 0xffff), t, (int)check, (int)r);
    return r;
}

static void aeg88_disc(id qv, SEL cmd)
{
    if (atomic_fetch_add(&aeg88_disc_n, 1) < 6)
        aeg88_log("qv=%04lx discardContents", (unsigned long)((uintptr_t)qv & 0xffff));
    orig_disc(qv, cmd);
}

static void aeg88_install_qv(void)
{
    if (atomic_exchange(&aeg88_qv_inited, 1) != 0) return;
    Class qv = objc_getClass("CLKUIMetalQuadView");
    if (!qv) qv = objc_getClass("CLKUIQuadView");
    Class nuni = objc_getClass("NUNIAstronomyVistaView");
    int h_p = 0, h_rs1 = 0, h_rs2 = 0, h_rs3 = 0, h_lo = 0, h_mw = 0, h_aq = 0;
    if (qv) {
        Method m;
        if ((m = aeg88_method_n(qv, "setPaused:", "v", 3, "Bc", NULL, NULL, NULL))) {
            orig_set_paused = (void (*)(id, SEL, BOOL))method_getImplementation(m);
            sdr_replace(qv, m, (IMP)aeg88_set_paused);
            h_p = 1;
        }
        if ((m = aeg88_method_n(qv, "renderSynchronouslyWithImageQueueDiscard:", "Bc", 3, "Bc", NULL, NULL, NULL))) {
            orig_rs1 = (BOOL (*)(id, SEL, BOOL))method_getImplementation(m);
            sdr_replace(qv, m, (IMP)aeg88_rs1);
            h_rs1 = 1;
        }
        if ((m = aeg88_method_n(qv, "renderSynchronouslyWithImageQueueDiscard:inGroup:", "Bc", 4, "Bc", "@", NULL, NULL))) {
            orig_rs2 = (BOOL (*)(id, SEL, BOOL, id))method_getImplementation(m);
            sdr_replace(qv, m, (IMP)aeg88_rs2);
            h_rs2 = 1;
        }
        if ((m = aeg88_method_n(qv, "renderSynchronouslyWithImageQueueDiscard:inGroup:completion:", "Bc", 5, "Bc", "@", "@", NULL))) {
            orig_rs3 = (BOOL (*)(id, SEL, BOOL, id, id))method_getImplementation(m);
            sdr_replace(qv, m, (IMP)aeg88_rs3);
            h_rs3 = 1;
        }
        if ((m = aeg88_method_n(qv, "_displayAndCheckForDrawable:", "Bc", 3, "Bc", NULL, NULL, NULL))) {
            orig_dchk = (BOOL (*)(id, SEL, BOOL))method_getImplementation(m);
            sdr_replace(qv, m, (IMP)aeg88_dchk);
        }
        if ((m = aeg88_method_n(qv, "_prepareAndRenderForTime:inGroup:checkForDrawable:completion:", "Bc", 6, "d", "@", "Bc", "@"))) {
            orig_prep = (BOOL (*)(id, SEL, double, id, BOOL, id))method_getImplementation(m);
            sdr_replace(qv, m, (IMP)aeg88_prep);
        }
        if ((m = aeg88_method_n(qv, "discardContents", "v", 2, NULL, NULL, NULL, NULL))) {
            orig_disc = (void (*)(id, SEL))method_getImplementation(m);
            sdr_replace(qv, m, (IMP)aeg88_disc);
        }
        if ((m = aeg88_method_n(qv, "layoutSubviews", "v", 2, NULL, NULL, NULL, NULL))) {
            orig_layout = (void (*)(id, SEL))method_getImplementation(m);
            sdr_replace(qv, m, (IMP)aeg88_layout);
            h_lo = 1;
        }
        if ((m = aeg88_method_n(qv, "didMoveToWindow", "v", 2, NULL, NULL, NULL, NULL))) {
            orig_move_win = (void (*)(id, SEL))method_getImplementation(m);
            sdr_replace(qv, m, (IMP)aeg88_move_win);
            h_mw = 1;
        }
        if ((m = aeg88_method_n(qv, "addQuad:", "v", 3, "@", NULL, NULL, NULL))) {
            orig_add_quad = (void (*)(id, SEL, id))method_getImplementation(m);
            sdr_replace(qv, m, (IMP)aeg88_add_quad);
            h_aq = 1;
            aeg88_have_aq = 1;
        }
    }
    aeg88_log("qv=%d nuni=%d h=p:%d,r1:%d,r2:%d,r3:%d,lo:%d,mw:%d,aq:%d",
              qv != NULL, nuni != NULL, h_p, h_rs1, h_rs2, h_rs3, h_lo, h_mw, h_aq);
}

static void sdr_format(id layer, SEL cmd, uintptr_t requested)
{
    aeg88_install_qv();
    uintptr_t effective = s21_poster_sdr_format(requested);
    sdr_log("S21SDR68: pixelFormat %lu -> %lu", (unsigned long)requested, (unsigned long)effective);
    original_format(layer, cmd, effective);
}
static void sdr_edr(id layer, SEL cmd, BOOL requested)
{
    sdr_log("S21SDR68: extended range %d -> 0", (int)requested);
    original_edr(layer, cmd, NO);
}
static id sdr_drawable(id layer, SEL cmd)
{
    id result = original_drawable(layer, cmd);
    sdr_log("S21SDR68: nextDrawable %s", result ? "non-nil" : "nil");
    return result;
}
/* Validate the method type, and add an override if it was inherited. Never modify
 * a superclass implementation shared with other layer classes. */
static Method sdr_method(Class c, const char *name, char ret, const char *arg)
{
    Method m = class_getInstanceMethod(c, sel_registerName(name));
    if (!m || method_getNumberOfArguments(m) != (arg ? 3u : 2u)) return NULL;
    char enc[32];
    method_getReturnType(m, enc, sizeof(enc));
    if (enc[0] != ret) return NULL;
    if (arg) {
        method_getArgumentType(m, 2, enc, sizeof(enc));
        if (!strchr(arg, enc[0]) || !enc[0]) return NULL;
    }
    return m;
}
static void sdr_replace(Class c, Method m, IMP replacement)
{
    if (!class_addMethod(c, method_getName(m), replacement, method_getTypeEncoding(m)))
        method_setImplementation(m, replacement);
}
static void sdr_install(void)
{
    if (!s21_poster_sdr_process(getprogname())) return;
    (void)dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_NOW | RTLD_LOCAL);
    Class c = objc_getClass("CAMetalLayer");
    if (!c) { sdr_log("S21SDR68: CAMetalLayer class unavailable"); return; }
    Method f = sdr_method(c, "setPixelFormat:", 'v', "Q");
    Method e = sdr_method(c, "setWantsExtendedDynamicRangeContent:", 'v', "Bc");
    Method d = sdr_method(c, "nextDrawable", '@', NULL);
    Method sz = aeg88_method_n(c, "setDrawableSize:", "v", 3, "{", NULL, NULL, NULL);
    Method pw = sdr_method(c, "setPresentsWithTransaction:", 'v', "Bc");
    Method dp = sdr_method(c, "display", 'v', NULL);
    if (f) { original_format = (void (*)(id, SEL, uintptr_t))method_getImplementation(f); sdr_replace(c, f, (IMP)sdr_format); }
    if (e) { original_edr = (void (*)(id, SEL, BOOL))method_getImplementation(e); sdr_replace(c, e, (IMP)sdr_edr); }
    if (d) { original_drawable = (id (*)(id, SEL))method_getImplementation(d); sdr_replace(c, d, (IMP)sdr_drawable); }
    if (sz) {
        char enc[64];
        method_getArgumentType(sz, 2, enc, sizeof(enc));
        if (strstr(enc, "=dd}") != NULL) {
            orig_set_size = (void (*)(id, SEL, s21_cgsize_t))method_getImplementation(sz);
            sdr_replace(c, sz, (IMP)aeg88_set_size);
        }
    }
    if (pw) { orig_set_pwt = (void (*)(id, SEL, BOOL))method_getImplementation(pw); sdr_replace(c, pw, (IMP)aeg88_set_pwt); }
    if (dp) { orig_layer_disp = (void (*)(id, SEL))method_getImplementation(dp); sdr_replace(c, dp, (IMP)aeg88_layer_disp); }
    sdr_log("S21SDR68: Aegir hooks format=%d edr=%d drawable=%d", f != NULL, e != NULL, d != NULL);
}

__attribute__((constructor)) static void
s21_metalon_start(void)
{
	sdr_install();
	/* MPS has no kernels for this GPU: its failures become nil instead of an abort, so CoreImage
	 * falls back to its own Metal kernels (as Jesvi-iOS's metalon does). */
	void *metal = dlopen("/System/Library/Frameworks/Metal.framework/Metal", RTLD_NOW | RTLD_GLOBAL);
	void (*set_mode)(uint64_t, uint32_t) =
	    metal ? (void (*)(uint64_t, uint32_t))dlsym(metal, "MTLFailureTypeSetErrorModeType") : NULL;
	if (set_mode != NULL)
		for (uint64_t t = 0; t < 5; t++)
			set_mode(t, 4);
}

