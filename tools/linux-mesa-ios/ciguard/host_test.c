/*
 * Host test (macOS) of libs21ci: "early" loads the stand-in CIContext first, checks its fallback answers non-nil,
 * then loads the guard (its constructor swaps the method); "late" loads the guard first (no CIContext yet), then the
 * stand-in (the add-image callback swaps it). Both must end with the fallback answering nil.
 * Usage: host_test early|late <libs21ci.dylib> <libfakeci.dylib>
 */
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <stdio.h>
#include <string.h>

/* 1: the GL fallback answers non-nil, 0: it answers nil, -1: there is no CIContext */
static int
fallback(void)
{
	Class c = objc_getClass("CIContext");
	SEL s = sel_registerName("internalGLContextWithOptions:");

	if (c == Nil) {
		return -1;
	}
	return ((id (*)(id, SEL, id))objc_msgSend)((id)c, s, nil) != nil;
}

static int
load(const char *path)
{
	if (dlopen(path, RTLD_NOW) == NULL) {
		fprintf(stderr, "host_test: %s\n", dlerror());
		return -1;
	}
	return 0;
}

int
main(int argc, char **argv)
{
	if (argc != 4) {
		fprintf(stderr, "usage: host_test early|late libs21ci.dylib libfakeci.dylib\n");
		return 2;
	}
	if (strcmp(argv[1], "early") == 0) {
		if (load(argv[3]) || fallback() != 1) {
			fprintf(stderr, "host_test early: the stand-in does not answer\n");
			return 1;
		}
		if (load(argv[2])) {
			return 1;
		}
	} else {
		if (load(argv[2])) {
			return 1;
		}
		if (objc_getClass("CIContext") != Nil) {
			fprintf(stderr, "host_test late: CIContext exists before the stand-in\n");
			return 1;
		}
		if (load(argv[3])) {
			return 1;
		}
	}
	if (fallback() != 0) {
		fprintf(stderr, "host_test %s: the GL fallback still answers\n", argv[1]);
		return 1;
	}
	printf("host_test %s: the GL fallback answers nil\n", argv[1]);
	return 0;
}
