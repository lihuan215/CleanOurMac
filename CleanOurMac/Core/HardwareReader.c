#include "HardwareReader.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <IOKit/hidsystem/IOHIDEventSystemClient.h>
#include <IOKit/hidsystem/IOHIDServiceClient.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach/vm_purgable.h>

// MARK: - NVMe SMART
// 参考 editwe/disk-health（MIT）的 HealthReader.c 移植：只读内置 Apple NVMe SSD 的 SMART 日志。

static void copy_trimmed(char *dst, size_t dstlen, const uint8_t *src, size_t srclen) {
    size_t n = srclen;
    while (n > 0 && (src[n - 1] == ' ' || src[n - 1] == 0)) { n--; }
    size_t start = 0;
    while (start < n && src[start] == ' ') { start++; }
    if (n - start >= dstlen) { n = start + dstlen - 1; }
    memcpy(dst, src + start, n - start);
    dst[n - start] = '\0';
}

int com_read_nvme_health(COMNVMeHealth *out) {
    if (!out) { return -1; }
    memset(out, 0, sizeof(*out));

    CFMutableDictionaryRef matching = IOServiceMatching("IOService");
    if (!matching) {
        snprintf(out->error, sizeof(out->error), "cannot create matching dictionary");
        return -2;
    }
    CFMutableDictionaryRef propmatch = CFDictionaryCreateMutable(
        kCFAllocatorDefault, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!propmatch) {
        CFRelease(matching);
        snprintf(out->error, sizeof(out->error), "cannot create property match");
        return -2;
    }
    CFDictionarySetValue(propmatch, CFSTR(kIOPropertyNVMeSMARTCapableKey), kCFBooleanTrue);
    CFDictionarySetValue(matching, CFSTR(kIOPropertyMatchKey), propmatch);
    CFRelease(propmatch);

    io_iterator_t iter = 0;
    // IOServiceGetMatchingServices 会接管 matching 字典的引用，之后不能再 CFRelease
    if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) != KERN_SUCCESS) {
        snprintf(out->error, sizeof(out->error), "IOServiceGetMatchingServices failed");
        return -3;
    }

    int result = -4;
    io_service_t svc;
    while ((svc = IOIteratorNext(iter))) {
        IOCFPlugInInterface **plug = NULL;
        SInt32 score = 0;
        if (IOCreatePlugInInterfaceForService(svc, kIONVMeSMARTUserClientTypeID,
                                              kIOCFPlugInInterfaceID, &plug, &score) != KERN_SUCCESS || !plug) {
            IOObjectRelease(svc);
            continue;
        }

        IONVMeSMARTInterface **smart = NULL;
        CFUUIDBytes uuid = CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID);
        if ((*plug)->QueryInterface(plug, uuid, (LPVOID *)&smart) != S_OK || !smart) {
            IODestroyPlugInInterface(plug);
            IOObjectRelease(svc);
            continue;
        }

        NVMeSMARTData d;
        memset(&d, 0, sizeof(d));
        IOReturn r = (*smart)->SMARTReadData(smart, &d);
        if (r != kIOReturnSuccess) {
            (*smart)->Release(smart);
            IODestroyPlugInInterface(plug);
            IOObjectRelease(svc);
            continue;
        }

        char model[64] = "APPLE SSD";
        char serial[32] = "";
        char firmware[16] = "";
        uint8_t *ident = calloc(1, 4096);
        if (ident) {
            if ((*smart)->GetIdentifyData(smart, ident, 0) == kIOReturnSuccess) {
                copy_trimmed(serial, sizeof(serial), ident + 4, 20);
                copy_trimmed(model, sizeof(model), ident + 24, 40);
                copy_trimmed(firmware, sizeof(firmware), ident + 64, 8);
            }
            free(ident);
        }

        out->ok = 1;
        strncpy(out->model, model, sizeof(out->model) - 1);
        strncpy(out->serial, serial, sizeof(out->serial) - 1);
        strncpy(out->firmware, firmware, sizeof(out->firmware) - 1);
        out->criticalWarning = d.CRITICAL_WARNING;
        out->temperatureC = d.TEMPERATURE > 0 ? (double)d.TEMPERATURE - 273.15 : 0;
        out->availableSpare = d.AVAILABLE_SPARE;
        out->spareThreshold = d.AVAILABLE_SPARE_THRESHOLD;
        out->percentageUsed = d.PERCENTAGE_USED;
        out->bytesWritten = (uint64_t)(d.DATA_UNITS_WRITTEN[0] * 512000ULL);
        out->bytesRead = (uint64_t)(d.DATA_UNITS_READ[0] * 512000ULL);
        out->powerOnHours = (uint64_t)d.POWER_ON_HOURS[0];
        out->powerCycles = (uint64_t)d.POWER_CYCLES[0];
        out->unsafeShutdowns = (uint64_t)d.UNSAFE_SHUTDOWNS[0];
        out->mediaErrors = (uint64_t)d.MEDIA_ERRORS[0];

        (*smart)->Release(smart);
        IODestroyPlugInInterface(plug);
        IOObjectRelease(svc);
        result = 0;
        break;
    }

    IOObjectRelease(iter);

    if (result != 0) {
        snprintf(out->error, sizeof(out->error), "no NVMe SMART capable disk");
    }
    return result;
}

// MARK: - Apple Silicon HID 温度传感器
// 参考 exelban/stats（MIT）Modules/Sensors/reader.m：通过 IOHIDEventSystemClient
// 读取 AppleVendor 温度传感器。相关函数未出现在公开头文件中，这里显式声明。

typedef struct __IOHIDEvent *COMIOHIDEventRef;
typedef double COMIOHIDFloat;

#define COM_IOHID_EVENT_FIELD_BASE(type) ((type) << 16)
#define COM_IOHID_EVENT_TYPE_TEMPERATURE 15
#define COM_HID_PAGE_APPLE_VENDOR 0xff00
#define COM_HID_USAGE_TEMPERATURE_SENSOR 0x0005

IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef match);
COMIOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, int32_t options, int64_t timestamp);
COMIOHIDFloat IOHIDEventGetFloatValue(COMIOHIDEventRef event, int32_t field);

static pthread_mutex_t gHIDLock = PTHREAD_MUTEX_INITIALIZER;
static IOHIDEventSystemClientRef gHIDClient = NULL;
static CFArrayRef gHIDServices = NULL;
static CFAbsoluteTime gHIDLastDiscovery = 0;
static int gHIDMissingEvents = 0;

static void hid_release_locked(void) {
    if (gHIDServices) { CFRelease(gHIDServices); gHIDServices = NULL; }
    if (gHIDClient) { CFRelease(gHIDClient); gHIDClient = NULL; }
    gHIDLastDiscovery = 0;
    gHIDMissingEvents = 0;
}

static int hid_discover_locked(void) {
    if (!gHIDClient) {
        gHIDClient = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
        if (!gHIDClient) { return 0; }
        int32_t page = COM_HID_PAGE_APPLE_VENDOR;
        int32_t usage = COM_HID_USAGE_TEMPERATURE_SENSOR;
        CFNumberRef pageNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &page);
        CFNumberRef usageNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &usage);
        const void *keys[2] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
        const void *vals[2] = { pageNum, usageNum };
        CFDictionaryRef matching = CFDictionaryCreate(kCFAllocatorDefault, keys, vals, 2,
                                                      &kCFTypeDictionaryKeyCallBacks,
                                                      &kCFTypeDictionaryValueCallBacks);
        if (matching) {
            IOHIDEventSystemClientSetMatching(gHIDClient, matching);
            CFRelease(matching);
        }
        if (pageNum) { CFRelease(pageNum); }
        if (usageNum) { CFRelease(usageNum); }
    }

    gHIDLastDiscovery = CFAbsoluteTimeGetCurrent();
    if (gHIDServices) { CFRelease(gHIDServices); gHIDServices = NULL; }
    gHIDServices = IOHIDEventSystemClientCopyServices(gHIDClient);
    if (!gHIDServices || CFArrayGetCount(gHIDServices) == 0) {
        hid_release_locked();
        return 0;
    }
    return 1;
}

int com_read_hid_temperature_sensors(COMHIDSensor *out, int maxCount) {
    pthread_mutex_lock(&gHIDLock);

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    CFAbsoluteTime interval = gHIDMissingEvents ? 5 : 60;
    if (!gHIDServices || now - gHIDLastDiscovery >= interval) {
        if (!hid_discover_locked() && !gHIDServices) {
            pthread_mutex_unlock(&gHIDLock);
            return 0;
        }
    }
    if (!gHIDServices) {
        pthread_mutex_unlock(&gHIDLock);
        return 0;
    }

    int count = 0;
    gHIDMissingEvents = 0;
    CFIndex total = CFArrayGetCount(gHIDServices);
    for (CFIndex i = 0; i < total; i++) {
        IOHIDServiceClientRef service = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(gHIDServices, i);
        COMIOHIDEventRef event = IOHIDServiceClientCopyEvent(service, COM_IOHID_EVENT_TYPE_TEMPERATURE, 0, 0);
        if (!event) {
            gHIDMissingEvents = 1;
            continue;
        }
        double value = IOHIDEventGetFloatValue(event, COM_IOHID_EVENT_FIELD_BASE(COM_IOHID_EVENT_TYPE_TEMPERATURE));
        CFRelease(event);

        if (out && count < maxCount) {
            CFTypeRef product = IOHIDServiceClientCopyProperty(service, CFSTR("Product"));
            char name[128] = "";
            if (product && CFGetTypeID(product) == CFStringGetTypeID()) {
                CFStringGetCString((CFStringRef)product, name, sizeof(name), kCFStringEncodingUTF8);
            }
            if (product) { CFRelease(product); }
            strncpy(out[count].name, name, sizeof(out[count].name) - 1);
            out[count].name[sizeof(out[count].name) - 1] = '\0';
            out[count].value = value;
        }
        count++;
    }

    pthread_mutex_unlock(&gHIDLock);
    return count > maxCount && out ? maxCount : count;
}

void com_reset_hid_sensors(void) {
    pthread_mutex_lock(&gHIDLock);
    hid_release_locked();
    pthread_mutex_unlock(&gHIDLock);
}

// MARK: - 可回收内存释放
// 参考 RobiiAragon/FreeRAMMac（MIT）：请求内核丢弃可回收内存，无需 root 或特权助手。

int com_purge_purgable_memory(void) {
    int state = 0;
    kern_return_t kr = mach_vm_purgable_control(mach_task_self(), 0, VM_PURGABLE_PURGE_ALL, &state);
    return kr == KERN_SUCCESS ? 0 : (int)kr;
}
