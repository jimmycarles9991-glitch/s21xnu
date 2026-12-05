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

typedef mach_port_t io_object_t;
typedef io_object_t io_registry_entry_t;
typedef char io_name_t[128];
typedef uint32_t IOOptionBits;

extern CFTypeRef IORegistryEntryCreateCFProperty(io_registry_entry_t, CFStringRef, CFAllocatorRef, IOOptionBits);
extern CFTypeRef IORegistryEntrySearchCFProperty(io_registry_entry_t, const io_name_t, CFStringRef, CFAllocatorRef,
                                                 IOOptionBits);
extern kern_return_t IORegistryEntryCreateCFProperties(io_registry_entry_t, CFMutableDictionaryRef *, CFAllocatorRef,
                                                       IOOptionBits);
extern boolean_t IOObjectConformsTo(io_object_t, const io_name_t);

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

__attribute__((constructor)) static void
s21_metalon_start(void)
{
	/* MPS has no kernels for this GPU: its failures become nil instead of an abort, so CoreImage
	 * falls back to its own Metal kernels (as Jesvi-iOS's metalon does). */
	void *metal = dlopen("/System/Library/Frameworks/Metal.framework/Metal", RTLD_NOW | RTLD_GLOBAL);
	void (*set_mode)(uint64_t, uint32_t) =
	    metal ? (void (*)(uint64_t, uint32_t))dlsym(metal, "MTLFailureTypeSetErrorModeType") : NULL;
	if (set_mode != NULL)
		for (uint64_t t = 0; t < 5; t++)
			set_mode(t, 4);
}
