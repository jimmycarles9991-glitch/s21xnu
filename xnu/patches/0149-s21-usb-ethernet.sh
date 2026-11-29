#!/bin/bash
# S21: make the CDC-ECM en1 from 0100 visible to iOS's network configuration.
# ue0 had working L2/IP (kernel UDP logs, pings) but configd ignored it: it
# enumerates IONetworkInterface objects, its interface namer waits for
# IONetworkStack, and on iOS this NO_KEXTD kernel also waits for a daemon that
# does not exist. Publish all three stand-ins under the platform/IOResources,
# with en1's BSD name, type, unit, MAC and built-in properties.
# Boot-arg gate: s21usb=3/4 (the same modes that start the USB gadget).
# Compiled into SweetMali.cpp like 0127/0142/0145: adding a line to
# iokit/conf/files.arm64 breaks every later patch of that list.
# 0142 already defines IONetworkInterface; this does not duplicate it.
set -euo pipefail

[[ "${MACHINE_CONFIG:-}" == SWEET ]] || exit 0
[[ -f iokit/Kernel/arm/SweetMali.cpp ]] || exit 1

python3 - <<'PY'
p = 'iokit/Kernel/arm/SweetMali.cpp'
s = open(p).read()
if '0149-s21-usb-ethernet.sh' in s:
    raise SystemExit(0)
if 'class IONetworkInterface' not in s:
    raise SystemExit('0149: IONetworkInterface from 0142 is missing; patch order is wrong')
if 'class IONetworkStack' in s:
    raise SystemExit('0149: IONetworkStack is already defined')

s += r'''

/* ---- 0149-s21-usb-ethernet.sh: configd-visible en1 over USB ---- */
#include <IOKit/IOLib.h>
#include <IOKit/IOKitKeys.h>
#include <IOKit/IOPlatformExpert.h>
#include <IOKit/IOService.h>
#include <IOKit/IOUserClient.h>
#include <libkern/c++/OSArray.h>
#include <libkern/c++/OSData.h>
#include <libkern/c++/OSDictionary.h>
#include <libkern/c++/OSKext.h>
#include <libkern/c++/OSNumber.h>
#include <libkern/c++/OSString.h>
#include <pexpert/pexpert.h>
#include <sys/proc.h>

extern "C" int sweet_s21_usbnet_iokit_start(void);
extern "C" void SweetIOKitDaemonStandIn(void);

/* The namer's object: it only has to be openable. The BSD KPI has already
 * named en1, so a request through setProperties() is answered "unsupported".
 */
class IONetworkStack : public IOService
{
	OSDeclareDefaultStructors(IONetworkStack);
};
OSDefineMetaClassAndStructors(IONetworkStack, IOService);

class IONetworkStackUserClient : public IOUserClient
{
	OSDeclareDefaultStructors(IONetworkStackUserClient);

public:
	virtual bool start(IOService *provider) APPLE_KEXT_OVERRIDE;
	virtual IOReturn clientClose(void) APPLE_KEXT_OVERRIDE;
	virtual IOReturn setProperties(OSObject *properties) APPLE_KEXT_OVERRIDE;
};
OSDefineMetaClassAndStructors(IONetworkStackUserClient, IOUserClient);

static void
s21_usbnet_watch_busy(void *argument __unused)
{
	static const unsigned at[] = { 10, 60, 180 };
	unsigned waited = 0;

	for (unsigned i = 0; i < sizeof(at) / sizeof(at[0]); i++) {
		IOSleep((at[i] - waited) * 1000);
		waited = at[i];
		IOService *root = IOService::getServiceRoot();
		IOLog("S21 USBNET IOKit: %u s after configd, registry busy=%u\n", at[i],
		    root == NULL ? 999u : (unsigned)root->getBusyState());
	}
	IOExitThread();
}

bool
IONetworkStackUserClient::start(IOService *provider)
{
	char who[32] = "?";
	IOService *root = IOService::getServiceRoot();

	if (!IOUserClient::start(provider)) {
		return false;
	}
	proc_selfname(who, sizeof(who));
	IOLog("S21 USBNET IOKit: IONetworkStack opened by %s (busy=%u)\n", who,
	    root == NULL ? 999u : (unsigned)root->getBusyState());
	static bool watching;
	if (!watching) {
		watching = true;
		(void)IOCreateThread(s21_usbnet_watch_busy, NULL);
	}
	return true;
}

IOReturn
IONetworkStackUserClient::clientClose(void)
{
	if (!isInactive()) {
		terminate();
	}
	return kIOReturnSuccess;
}

IOReturn
IONetworkStackUserClient::setProperties(OSObject *properties)
{
	static unsigned said;

	(void)properties;
	if (said++ < 4) {
		IOLog("S21 USBNET IOKit: asked to name an interface; en1 is already named\n");
	}
	return kIOReturnUnsupported;
}

/* Class names SystemConfiguration matches when it lists Ethernet interfaces.
 * addNetworkInterface -c checks the interface's first two IOService parents with
 * IOObjectConformsTo(); use one of the launchd daemon's accepted controller
 * classes so it can create an SCNetworkService for en1. The Wi-Fi stand-in in
 * 0142 defines IONetworkInterface already.
 */
class IOEthernetController : public IOService
{
	OSDeclareDefaultStructors(IOEthernetController);
};
OSDefineMetaClassAndStructors(IOEthernetController, IOService);

class IOEthernetInterface : public IONetworkInterface
{
	OSDeclareDefaultStructors(IOEthernetInterface);
};
OSDefineMetaClassAndStructors(IOEthernetInterface, IONetworkInterface);

class AppleUSBECMData : public IOEthernetController
{
	OSDeclareDefaultStructors(AppleUSBECMData);
};
OSDefineMetaClassAndStructors(AppleUSBECMData, IOEthernetController);

class S21USBEthernetInterface : public IOEthernetInterface
{
	OSDeclareDefaultStructors(S21USBEthernetInterface);

public:
	virtual IOReturn newUserClient(task_t owningTask, void *securityID, UInt32 type, OSDictionary *properties,
	    IOUserClient **handler) APPLE_KEXT_OVERRIDE;
};
OSDefineMetaClassAndStructors(S21USBEthernetInterface, IOEthernetInterface);

IOReturn
S21USBEthernetInterface::newUserClient(task_t owningTask, void *securityID, UInt32 type, OSDictionary *properties,
    IOUserClient **handler)
{
	static unsigned said;

	(void)owningTask;
	(void)securityID;
	(void)properties;
	(void)handler;
	if (said++ < 8) {
		IOLog("S21 USBNET IOKit: en1 user client type %u is not offered; use the BSD ioctl path\n",
		    (unsigned)type);
	}
	return kIOReturnUnsupported;
}

static IOService *
s21_usbnet_publish(IOService *service, IOService *provider, const char *name)
{
	if (service == NULL || !service->attach(provider)) {
		OSSafeReleaseNULL(service);
		return NULL;
	}
	service->setName(name);
	if (!service->start(provider)) {
		service->detach(provider);
		service->release();
		return NULL;
	}
	service->registerService();
	return service;
}

/* configd's PreferencesMonitor treats a built-in interface with
 * HiddenConfiguration and NetworkConfigurationOverrides as an Apple
 * pre-configured service (anonbeat1 0092 / Bergamota 0110). Build those
 * properties before registerService() so it creates the en1 service itself:
 * manual IPv4, router, and the host DNS relay with public fallbacks.
 */
static OSArray *
s21_usbnet_strings(const char *first, const char *second, const char *third)
{
	OSArray *array = OSArray::withCapacity(3);
	const char *items[3] = { first, second, third };

	if (array == NULL) {
		return NULL;
	}
	for (unsigned i = 0; i < 3; i++) {
		if (items[i] == NULL) {
			continue;
		}
		OSString *value = OSString::withCString(items[i]);
		if (value == NULL) {
			array->release();
			return NULL;
		}
		array->setObject(value);
		value->release();
	}
	return array;
}

static void
s21_usbnet_set_overrides(IOService *interface)
{
	OSDictionary *overrides = OSDictionary::withCapacity(2);
	OSDictionary *ipv4 = OSDictionary::withCapacity(4);
	OSDictionary *dns = OSDictionary::withCapacity(1);
	OSArray *addresses = s21_usbnet_strings("192.168.7.2", NULL, NULL);
	OSArray *masks = s21_usbnet_strings("255.255.255.0", NULL, NULL);
	OSArray *servers = s21_usbnet_strings("192.168.7.1", "1.1.1.1", "8.8.8.8");
	OSString *method = OSString::withCString("Manual");
	OSString *router = OSString::withCString("192.168.7.1");

	if (overrides != NULL && ipv4 != NULL && dns != NULL && addresses != NULL &&
	    masks != NULL && servers != NULL && method != NULL && router != NULL) {
		ipv4->setObject("ConfigMethod", method);
		ipv4->setObject("Addresses", addresses);
		ipv4->setObject("SubnetMasks", masks);
		ipv4->setObject("Router", router);
		dns->setObject("ServerAddresses", servers);
		overrides->setObject("IPv4", ipv4);
		overrides->setObject("DNS", dns);
		interface->setProperty("NetworkConfigurationOverrides", overrides);
	} else {
		IOLog("S21 USBNET IOKit: could not build NetworkConfigurationOverrides\n");
	}
	OSSafeReleaseNULL(overrides);
	OSSafeReleaseNULL(ipv4);
	OSSafeReleaseNULL(dns);
	OSSafeReleaseNULL(addresses);
	OSSafeReleaseNULL(masks);
	OSSafeReleaseNULL(servers);
	OSSafeReleaseNULL(method);
	OSSafeReleaseNULL(router);
}

/* This kernel is built with the macOS SDK's NO_KEXTD, so StartIOKitMatching()
 * holds a busy count until kernelmanagerd checks in. iOS has no such daemon;
 * without this call the registry never goes quiet and configd's interface
 * namer waits five minutes before SCNetworkInterfaceCopyAll() returns.
 */
void
SweetIOKitDaemonStandIn(void)
{
	static bool done;
	IOService *root = IOService::getServiceRoot();

	if (done || !OSKext::iokitDaemonAvailable()) {
		return;
	}
	done = true;
	IOLog("S21 USBNET IOKit: no IOKit daemon on iOS: standing in for kernelmanagerd (busy=%u)\n",
	    root == NULL ? 999u : (unsigned)root->getBusyState());
	IOService::iokitDaemonLaunched();
}

int
sweet_s21_usbnet_iokit_start(void)
{
	static const uint8_t phone_mac[6] = { 0x02, 0x00, 0x5e, 0x77, 0xee, 0x02 };
	IOService *platform = NULL;
	IOService *resources = NULL;
	IOService *stack_service = NULL;
	IOService *controller_service = NULL;
	IONetworkStack *stack = NULL;
	AppleUSBECMData *controller = NULL;
	S21USBEthernetInterface *interface = NULL;
	OSData *mac = NULL;
	OSNumber *number = NULL;
	int mode = 0;

	if (!PE_parse_boot_argn("s21usb", &mode, sizeof(mode)) || (mode != 3 && mode != 4)) {
		return 0;
	}
	SweetIOKitDaemonStandIn();

	resources = IOService::getResourceService();
	platform = IOService::getPlatform();
	stack = OSTypeAlloc(IONetworkStack);
	if (resources != NULL && stack != NULL && stack->init()) {
		stack->setProperty(kIOUserClientClassKey, "IONetworkStackUserClient");
		stack_service = s21_usbnet_publish(stack, resources, "IONetworkStack");
	}
	if (stack_service == NULL) {
		OSSafeReleaseNULL(stack);
		IOLog("S21 USBNET IOKit: IONetworkStack was not published\n");
		return -1;
	}
	stack_service->release();
	IOLog("S21 USBNET IOKit: IONetworkStack published under IOResources\n");

	controller = OSTypeAlloc(AppleUSBECMData);
	interface = OSTypeAlloc(S21USBEthernetInterface);
	if (platform == NULL || controller == NULL || interface == NULL ||
	    !controller->init() || !interface->init()) {
		OSSafeReleaseNULL(controller);
		OSSafeReleaseNULL(interface);
		IOLog("S21 USBNET IOKit: cannot create the en1 services\n");
		return -1;
	}
	if ((mac = OSData::withBytes(phone_mac, sizeof(phone_mac))) != NULL) {
		controller->setProperty("IOMACAddress", mac);
		mac->release();
	}
	controller->setProperty("IOBuiltin", true);
	controller->setProperty("SelfNamed", true);
	controller_service = s21_usbnet_publish(controller, platform, "AppleUSBECMData");
	if (controller_service == NULL) {
		interface->release();
		IOLog("S21 USBNET IOKit: the Ethernet controller was not published\n");
		return -1;
	}

	interface->setProperty("IOInterfaceName", "en1");
	interface->setProperty("BSD Name", "en1");
	interface->setProperty("IOInterfaceNamePrefix", "en");
	if ((number = OSNumber::withNumber(6ULL, 32)) != NULL) {   /* IFT_ETHER */
		interface->setProperty("IOInterfaceType", number);
		number->release();
	}
	if ((number = OSNumber::withNumber(1ULL, 32)) != NULL) {
		interface->setProperty("IOInterfaceUnit", number);
		number->release();
	}
	interface->setProperty("IOBuiltin", true);
	interface->setProperty("IOPrimaryInterface", true);
	interface->setProperty("HiddenConfiguration", true);
	s21_usbnet_set_overrides(interface);
	if (s21_usbnet_publish(interface, controller_service, "S21USBEthernetInterface") == NULL) {
		IOLog("S21 USBNET IOKit: en1 was not published\n");
	} else {
		IOLog("S21 USBNET IOKit: en1 published (Ethernet over USB, 02:00:5e:77:ee:02, pre-configured)\n");
	}
	controller_service->release();
	return 0;
}
'''
open(p, 'w').write(s)
PY

echo "0149: en1 IOKit/configd stand-ins appended to SweetMali.cpp"
