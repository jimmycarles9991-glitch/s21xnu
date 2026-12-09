/*
 * Host test (macOS) of libs21ci: the stand-in CIContext is loaded first and its GL fallback must answer non-nil, then
 * the guard (its constructor swaps the method, as in an app where UIKit brought CoreImage) and it must answer nil.
 * Usage: host_test <libs21ci.dylib> <libfakeci.dylib>
 */
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <stdio.h>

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
	if (argc != 3) {
		fprintf(stderr, "usage: host_test libs21ci.dylib libfakeci.dylib\n");
		return 2;
	}
	if (load(argv[2]) || fallback() != 1) {
		fprintf(stderr, "host_test: the stand-in does not answer\n");
		return 1;
	}
	if (load(argv[1]) || fallback() != 0) {
		fprintf(stderr, "host_test: the GL fallback still answers\n");
		return 1;
	}
	printf("host_test: the GL fallback answers nil\n");
	return 0;
}
