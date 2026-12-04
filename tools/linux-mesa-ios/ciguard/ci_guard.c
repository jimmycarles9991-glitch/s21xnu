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
 * backboardd. Lines go to the kernel log through the GPU driver's log call ("user: S21CI: ..."); a sandboxed app that
 * may not open it just stays quiet.
 */
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <objc/runtime.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifndef S21CI_HOST
#include <IOKit/IOKitLib.h>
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

/*
 * CoreImage loaded after start (dlopen). dyld tells objc about new images before these callbacks, so the class is
 * known here (the host test's "late" order checks it). Not objc_addLoadImageFunc(): objc calls those with its
 * runtime lock held, and objc_getClass() takes it again.
 */
static void
image_added(const struct mach_header *mh, intptr_t slide)
{
	(void)mh;
	(void)slide;
	swap("loaded later");
}

static void __attribute__((constructor))
install(void)
{
	swap("at start");
	if (atomic_load(&swapped) == 0) {
		_dyld_register_func_for_add_image(image_added);
	}
}
