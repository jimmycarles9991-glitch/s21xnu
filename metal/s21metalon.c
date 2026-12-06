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
#include <objc/runtime.h>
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
static void sdr_format(id layer, SEL cmd, uintptr_t requested)
{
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
    if (f) { original_format = (void (*)(id, SEL, uintptr_t))method_getImplementation(f); sdr_replace(c, f, (IMP)sdr_format); }
    if (e) { original_edr = (void (*)(id, SEL, BOOL))method_getImplementation(e); sdr_replace(c, e, (IMP)sdr_edr); }
    if (d) { original_drawable = (id (*)(id, SEL))method_getImplementation(d); sdr_replace(c, d, (IMP)sdr_drawable); }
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

