/*
 * s21usbnet: publish the S21 CDC-ECM en1 USB tether to configd as a normal
 * SystemConfiguration service.
 *
 * The kernel already brings up en1 with 192.168.7.2/24, a default route via
 * 192.168.7.1 and a host-side DHCP/DNS relay.  configd still refuses to adopt a
 * bare BSD ifnet, so GUI apps gate on SCNetworkReachability and see no network.
 * This tool publishes the same dynamic-store keys as the working S9/sweet_k6a
 * ports, adapted to en1 and the S21 address plan.  It deliberately leaves
 * State:/Network/Global/IPv4 alone by default: the S9 notes tie forcing that
 * to a SpringBoard watchdog panic on weak compositors.  The narrow
 * s21global=1 boot arg publishes it for an A/B reachability test.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

/* iOS does not expose public SystemConfiguration headers to third parties. */
typedef const struct __SCDynamicStore *SCDynamicStoreRef;
extern SCDynamicStoreRef SCDynamicStoreCreate(CFAllocatorRef, CFStringRef, void *, void *);
extern Boolean SCDynamicStoreSetValue(SCDynamicStoreRef, CFStringRef, CFPropertyListRef);

typedef const struct __SCNetworkReachability *SCNetworkReachabilityRef;
typedef uint32_t SCNetworkReachabilityFlags;
extern SCNetworkReachabilityRef SCNetworkReachabilityCreateWithName(CFAllocatorRef, const char *);
extern Boolean SCNetworkReachabilityGetFlags(SCNetworkReachabilityRef, SCNetworkReachabilityFlags *);

#define SERVICE_ID "S21-USB-Ethernet"
#define SERVICE    "State:/Network/Service/" SERVICE_ID
#define IFACE      "en1"
#define ROUTER     "192.168.7.1"
#define SELF       "192.168.7.2"
#define MASK       "255.255.255.0"
#define GLOBAL     "State:/Network/Global/IPv4"

/* kSCNetworkReachabilityFlagsReachable and ...ConnectionRequired. */
#define FLAG_REACHABLE        0x2u
#define FLAG_CONNECTION_REQ   0x4u

static CFArrayRef
string_array(const char *const *items, int n)
{
	CFMutableArrayRef a = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);

	if (a == NULL) {
		return NULL;
	}
	for (int i = 0; i < n; i++) {
		CFStringRef s = CFStringCreateWithCString(NULL, items[i], kCFStringEncodingUTF8);

		if (s == NULL) {
			CFRelease(a);
			return NULL;
		}
		CFArrayAppendValue(a, s);
		CFRelease(s);
	}
	return a;
}

/* Exact whole-token match, so s21global=10 or xs21global=1 stay off. */
static int
boot_arg_is_one(const char *name)
{
	char args[2048];
	size_t size = sizeof(args);
	size_t length = strlen(name);

	if (sysctlbyname("kern.bootargs", args, &size, NULL, 0) != 0 || size == 0) {
		return 0;
	}
	if (size >= sizeof(args)) {
		size = sizeof(args) - 1;
	}
	args[size] = '\0';

	for (const char *at = args; *at != '\0';) {
		const char *token;

		while (*at == ' ' || *at == '\t' || *at == '\n') {
			at++;
		}
		token = at;
		while (*at != '\0' && *at != ' ' && *at != '\t' && *at != '\n') {
			at++;
		}
		if ((size_t)(at - token) == length + 2 && memcmp(token, name, length) == 0 &&
		    token[length] == '=' && token[length + 1] == '1') {
			return 1;
		}
	}
	return 0;
}

static int
publish(SCDynamicStoreRef store, const char *key, CFDictionaryRef value)
{
	CFStringRef k = CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8);
	Boolean ok = (k != NULL) && SCDynamicStoreSetValue(store, k, value);

	if (ok == false) {
		fprintf(stderr, "s21usbnet: could not set %s\n", key);
	}
	if (k != NULL) {
		CFRelease(k);
	}
	return ok ? 0 : -1;
}

static void
report(const char *when)
{
	SCNetworkReachabilityRef r = SCNetworkReachabilityCreateWithName(NULL, "www.apple.com");
	SCNetworkReachabilityFlags flags = 0;
	Boolean ok = (r != NULL) && SCNetworkReachabilityGetFlags(r, &flags);

	printf("s21usbnet: reachability %s: %s flags=0x%x reachable=%d needs-connection=%d\n",
	    when, ok ? "ok" : "FAILED", flags,
	    (flags & FLAG_REACHABLE) ? 1 : 0,
	    (flags & FLAG_CONNECTION_REQ) ? 1 : 0);
	fflush(stdout);
	if (r != NULL) {
		CFRelease(r);
	}
}

static int
publish_all(SCDynamicStoreRef store, int force_global)
{
	const char *addresses[] = { SELF };
	const char *masks[] = { MASK };
	const char *servers[] = { ROUTER, "1.1.1.1", "8.8.8.8" };
	CFMutableDictionaryRef ip = NULL, dns = NULL, link = NULL, global = NULL;
	CFArrayRef a = NULL, m = NULL, d = NULL;
	int rc = -1;

	ip = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
	    &kCFTypeDictionaryValueCallBacks);
	dns = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
	    &kCFTypeDictionaryValueCallBacks);
	link = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
	    &kCFTypeDictionaryValueCallBacks);
	if (force_global) {
		global = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
		    &kCFTypeDictionaryValueCallBacks);
	}
	a = string_array(addresses, 1);
	m = string_array(masks, 1);
	d = string_array(servers, 3);
	if (ip == NULL || dns == NULL || link == NULL || a == NULL || m == NULL || d == NULL ||
	    (force_global && global == NULL)) {
		fprintf(stderr, "s21usbnet: could not allocate property lists\n");
		goto out;
	}

	CFDictionarySetValue(ip, CFSTR("Addresses"), a);
	CFDictionarySetValue(ip, CFSTR("SubnetMasks"), m);
	CFDictionarySetValue(ip, CFSTR("Router"), CFSTR(ROUTER));
	CFDictionarySetValue(ip, CFSTR("InterfaceName"), CFSTR(IFACE));
	CFDictionarySetValue(dns, CFSTR("ServerAddresses"), d);
	CFDictionarySetValue(link, CFSTR("Active"), kCFBooleanTrue);
	if (force_global) {
		CFDictionarySetValue(global, CFSTR("PrimaryService"), CFSTR(SERVICE_ID));
		CFDictionarySetValue(global, CFSTR("Router"), CFSTR(ROUTER));
	}

	if (publish(store, SERVICE "/IPv4", ip) != 0 ||
	    publish(store, SERVICE "/DNS", dns) != 0 ||
	    publish(store, "State:/Network/Interface/" IFACE "/Link", link) != 0) {
		goto out;
	}
	if (force_global && publish(store, GLOBAL, global) != 0) {
		goto out;
	}
	rc = 0;

out:
	if (a != NULL) CFRelease(a);
	if (m != NULL) CFRelease(m);
	if (d != NULL) CFRelease(d);
	if (ip != NULL) CFRelease(ip);
	if (dns != NULL) CFRelease(dns);
	if (link != NULL) CFRelease(link);
	if (global != NULL) CFRelease(global);
	return rc;
}

int
main(void)
{
	SCDynamicStoreRef store = SCDynamicStoreCreate(NULL, CFSTR("s21usbnet"), NULL, NULL);
	int force_global = boot_arg_is_one("s21global");

	if (store == NULL) {
		fprintf(stderr, "s21usbnet: no dynamic store\n");
		return 1;
	}

	if (force_global) {
		printf("s21usbnet: s21global=1: publishing %s\n", GLOBAL);
		fflush(stdout);
	}
	report("before");
	if (publish_all(store, force_global) != 0) {
		fprintf(stderr, "s21usbnet: initial publish failed\n");
		return 1;
	}
	printf("s21usbnet: published %s on %s via %s, DNS %s first (%s)\n",
	    SERVICE_ID, IFACE, ROUTER, ROUTER,
	    force_global ? "s21global=1 forced primary" : "no forced primary");
	fflush(stdout);

	for (int i = 0; i < 5; i++) {
		sleep(2);
		report("after");
	}

	/* Keep the store entries alive if configd drops them during a reorder. */
	for (;;) {
		sleep(15);
		if (publish_all(store, force_global) != 0) {
			fprintf(stderr, "s21usbnet: republish failed\n");
		}
	}
}
