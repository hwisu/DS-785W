#include "ds785w_usb.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct ds785w_usb_handle {
    IOUSBDeviceInterface **device;
    IOUSBInterfaceInterface182 **interface;
    int device_opened;
    UInt8 bulk_in_pipe;
    UInt8 bulk_out_pipe;
    UInt8 interrupt_in_pipe;
    UInt16 interrupt_max_pkt;
    CFRunLoopSourceRef interrupt_async_source;
};

static int read_cf_int32_prop(io_service_t service, CFStringRef key, int32_t *out_val) {
    CFTypeRef ref = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    if (!ref) return 0;
    int ok = 0;
    if (CFGetTypeID(ref) == CFNumberGetTypeID()) {
        ok = CFNumberGetValue((CFNumberRef)ref, kCFNumberSInt32Type, out_val) ? 1 : 0;
    }
    CFRelease(ref);
    return ok;
}

static void read_cf_string_prop(io_service_t service, CFStringRef key, char *buf, size_t cap) {
    buf[0] = '\0';
    CFTypeRef ref = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    if (!ref) return;
    if (CFGetTypeID(ref) == CFStringGetTypeID()) {
        CFStringGetCString((CFStringRef)ref, buf, (CFIndex)cap, kCFStringEncodingUTF8);
    }
    CFRelease(ref);
}

int ds785w_usb_list_devices(
    uint16_t vendor_id,
    uint16_t product_id,
    ds785w_usb_device_info_t *out_list,
    int max_count
) {
    if (!out_list || max_count <= 0) return 0;

    CFMutableDictionaryRef matching = IOServiceMatching(kIOUSBDeviceClassName);
    if (!matching) return 0;

    io_iterator_t iter = 0;
    kern_return_t kr = IOServiceGetMatchingServices(MACH_PORT_NULL, matching, &iter);
    if (kr != KERN_SUCCESS || iter == 0) return 0;

    int found = 0;
    io_service_t dev = 0;
    while ((dev = IOIteratorNext(iter)) != 0) {
        int32_t vid = 0, pid = 0, loc = 0;
        if (read_cf_int32_prop(dev, CFSTR(kUSBVendorID), &vid) &&
            read_cf_int32_prop(dev, CFSTR(kUSBProductID), &pid) &&
            (uint16_t)vid == vendor_id &&
            (uint16_t)pid == product_id) {
            read_cf_int32_prop(dev, CFSTR(kUSBDevicePropertyLocationID), &loc);
            if (found < max_count) {
                out_list[found].location_id = (uint32_t)loc;
                read_cf_string_prop(dev, CFSTR("USB Product Name"), out_list[found].product_name, sizeof(out_list[found].product_name));
                if (out_list[found].product_name[0] == '\0') {
                    io_name_t reg_name;
                    if (IORegistryEntryGetName(dev, reg_name) == KERN_SUCCESS && reg_name[0] != '\0') {
                        strncpy(out_list[found].product_name, reg_name, sizeof(out_list[found].product_name) - 1);
                        out_list[found].product_name[sizeof(out_list[found].product_name) - 1] = '\0';
                    } else {
                        strncpy(out_list[found].product_name, "EPSON DS-785W", sizeof(out_list[found].product_name) - 1);
                        out_list[found].product_name[sizeof(out_list[found].product_name) - 1] = '\0';
                    }
                }
                found++;
            }
        }
        IOObjectRelease(dev);
    }
    IOObjectRelease(iter);
    return found;
}

ds785w_usb_handle_t *ds785w_usb_open(
    uint16_t vendor_id,
    uint16_t product_id,
    uint32_t location_id,
    int *out_err
) {
    if (out_err) *out_err = 0;

    CFMutableDictionaryRef matching = IOServiceMatching(kIOUSBDeviceClassName);
    if (!matching) {
        if (out_err) *out_err = 203;
        return NULL;
    }

    io_iterator_t iter = 0;
    kern_return_t kr = IOServiceGetMatchingServices(MACH_PORT_NULL, matching, &iter);
    if (kr != KERN_SUCCESS || iter == 0) {
        if (out_err) *out_err = 203;
        return NULL;
    }

    io_service_t matched_dev = 0;
    io_service_t candidate = 0;
    while ((candidate = IOIteratorNext(iter)) != 0) {
        int32_t vid = 0, pid = 0, loc = 0;
        if (read_cf_int32_prop(candidate, CFSTR(kUSBVendorID), &vid) &&
            read_cf_int32_prop(candidate, CFSTR(kUSBProductID), &pid) &&
            (uint16_t)vid == vendor_id &&
            (uint16_t)pid == product_id) {
            read_cf_int32_prop(candidate, CFSTR(kUSBDevicePropertyLocationID), &loc);
            if (location_id == 0 || (uint32_t)loc == location_id) {
                matched_dev = candidate;
                break;
            }
        }
        IOObjectRelease(candidate);
    }
    IOObjectRelease(iter);

    if (matched_dev == 0) {
        if (out_err) *out_err = 203;
        return NULL;
    }

    IOCFPlugInInterface **plug = NULL;
    SInt32 score = 0;
    kr = IOCreatePlugInInterfaceForService(matched_dev, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score);
    IOObjectRelease(matched_dev);
    if (kr != KERN_SUCCESS || !plug) {
        if (out_err) *out_err = 203;
        return NULL;
    }

    IOUSBDeviceInterface **dev = NULL;
    HRESULT hr = (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID), (LPVOID *)&dev);
    (*plug)->Release(plug);
    if (hr != 0 || !dev) {
        if (out_err) *out_err = 203;
        return NULL;
    }

    // Check active configuration first; CreateInterfaceIterator does not require USBDeviceOpen
    // when configuration 1 is already active, avoiding false exclusive-access conflicts with macOS daemons.
    int device_opened = 0;
    UInt8 cur_cfg = 0;
    IOReturn cfg_kr = (*dev)->GetConfiguration(dev, &cur_cfg);
    if (cfg_kr != kIOReturnSuccess || cur_cfg == 0) {
        IOReturn open_kr = kIOReturnError;
        for (int attempt = 0; attempt < 20; attempt++) {
            open_kr = (*dev)->USBDeviceOpen(dev);
            if (open_kr == kIOReturnSuccess) {
                device_opened = 1;
                break;
            }
            if (open_kr != kIOReturnExclusiveAccess) break;
            usleep(100000);
        }
        if (device_opened) {
            UInt8 num_configs = 0;
            if ((*dev)->GetNumberOfConfigurations(dev, &num_configs) == kIOReturnSuccess && num_configs > 0) {
                if ((*dev)->GetConfiguration(dev, &cur_cfg) != kIOReturnSuccess || cur_cfg == 0) {
                    IOUSBConfigurationDescriptorPtr cfg_desc = NULL;
                    if ((*dev)->GetConfigurationDescriptorPtr(dev, 0, &cfg_desc) == kIOReturnSuccess && cfg_desc) {
                        (*dev)->SetConfiguration(dev, cfg_desc->bConfigurationValue);
                    }
                }
            }
        } else if (cfg_kr == kIOReturnSuccess && cur_cfg == 0) {
            (*dev)->Release(dev);
            if (out_err) *out_err = (open_kr == kIOReturnExclusiveAccess) ? 304 : 203;
            return NULL;
        }
    }

    IOUSBFindInterfaceRequest req;
    req.bInterfaceClass = 0xFF;
    req.bInterfaceSubClass = kIOUSBFindInterfaceDontCare;
    req.bInterfaceProtocol = 0xFF;
    req.bAlternateSetting = kIOUSBFindInterfaceDontCare;

    io_iterator_t if_iter = 0;
    IOReturn ior = (*dev)->CreateInterfaceIterator(dev, &req, &if_iter);
    if (ior != kIOReturnSuccess || if_iter == 0) {
        if (device_opened) (*dev)->USBDeviceClose(dev);
        (*dev)->Release(dev);
        if (out_err) *out_err = 203;
        return NULL;
    }

    IOUSBInterfaceInterface182 **intf = NULL;
    UInt8 bulk_in = 0, bulk_out = 0, intr_in = 0;
    UInt16 intr_max_pkt = 0;
    IOReturn last_if_open_err = kIOReturnError;
    io_service_t if_svc = 0;
    while ((if_svc = IOIteratorNext(if_iter)) != 0) {
        IOCFPlugInInterface **if_plug = NULL;
        SInt32 if_score = 0;
        if (IOCreatePlugInInterfaceForService(if_svc, kIOUSBInterfaceUserClientTypeID, kIOCFPlugInInterfaceID, &if_plug, &if_score) == KERN_SUCCESS && if_plug) {
            IOUSBInterfaceInterface182 **cand = NULL;
            HRESULT ihr = (*if_plug)->QueryInterface(if_plug, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID182), (LPVOID *)&cand);
            (*if_plug)->Release(if_plug);
            if (ihr == 0 && cand) {
                UInt8 if_num = 0xFF;
                if ((*cand)->GetInterfaceNumber(cand, &if_num) == kIOReturnSuccess && if_num == 0) {
                    IOReturn if_kr = kIOReturnError;
                    for (int attempt = 0; attempt < 20; attempt++) {
                        if_kr = (*cand)->USBInterfaceOpen(cand);
                        if (if_kr == kIOReturnSuccess) break;
                        if (if_kr != kIOReturnExclusiveAccess) break;
                        usleep(100000);
                    }
                    last_if_open_err = if_kr;
                    if (if_kr == kIOReturnSuccess) {
                        UInt8 num_ep = 0;
                        if ((*cand)->GetNumEndpoints(cand, &num_ep) == kIOReturnSuccess) {
                            for (UInt8 p = 1; p <= num_ep; p++) {
                                UInt8 dir = 0, ep_num = 0, xfer = 0, interval = 0;
                                UInt16 max_pkt = 0;
                                if ((*cand)->GetPipeProperties(cand, p, &dir, &ep_num, &xfer, &max_pkt, &interval) == kIOReturnSuccess) {
                                    if (xfer == kUSBBulk) {
                                        if (dir == kUSBIn && bulk_in == 0) bulk_in = p;
                                        if (dir == kUSBOut && bulk_out == 0) bulk_out = p;
                                    } else if (xfer == kUSBInterrupt && dir == kUSBIn && intr_in == 0) {
                                        intr_in = p;
                                        intr_max_pkt = max_pkt;
                                    }
                                }
                            }
                        }
                        if (bulk_in != 0 && bulk_out != 0) {
                            intf = cand;
                            IOObjectRelease(if_svc);
                            break;
                        }
                        (*cand)->USBInterfaceClose(cand);
                    }
                }
                (*cand)->Release(cand);
            }
        }
        IOObjectRelease(if_svc);
    }
    IOObjectRelease(if_iter);

    if (!intf) {
        if (device_opened) (*dev)->USBDeviceClose(dev);
        (*dev)->Release(dev);
        if (out_err) *out_err = (last_if_open_err == kIOReturnExclusiveAccess) ? 304 : 203;
        return NULL;
    }

    ds785w_usb_handle_t *h = (ds785w_usb_handle_t *)calloc(1, sizeof(ds785w_usb_handle_t));
    if (!h) {
        (*intf)->USBInterfaceClose(intf);
        (*intf)->Release(intf);
        if (device_opened) (*dev)->USBDeviceClose(dev);
        (*dev)->Release(dev);
        if (out_err) *out_err = 203;
        return NULL;
    }
    h->device = dev;
    h->interface = intf;
    h->device_opened = device_opened;
    h->bulk_in_pipe = bulk_in;
    h->bulk_out_pipe = bulk_out;
    h->interrupt_in_pipe = intr_in;
    h->interrupt_max_pkt = intr_max_pkt;
    if (intr_in != 0) {
        CFRunLoopSourceRef async_src = NULL;
        if ((*intf)->CreateInterfaceAsyncEventSource(intf, &async_src) == kIOReturnSuccess && async_src) {
            h->interrupt_async_source = async_src;
        }
    }
    return h;
}

int ds785w_usb_write(
    ds785w_usb_handle_t *handle,
    const void *buf,
    uint32_t len,
    uint32_t timeout_ms
) {
    if (!handle || !handle->interface || (!buf && len > 0)) return -1;
    if (len == 0) return 0;
    IOReturn kr = (*handle->interface)->WritePipeTO(
        handle->interface,
        handle->bulk_out_pipe,
        (void *)buf,
        len,
        timeout_ms,
        timeout_ms
    );
    return (kr == kIOReturnSuccess) ? 0 : (int)kr;
}

int ds785w_usb_read(
    ds785w_usb_handle_t *handle,
    void *buf,
    uint32_t *inout_len,
    uint32_t timeout_ms
) {
    if (!handle || !handle->interface || !buf || !inout_len) return -1;
    uint32_t want = *inout_len;
    if (want == 0) return 0;

    uint32_t total = 0;
    uint8_t *dst = (uint8_t *)buf;
    while (total < want) {
        UInt32 chunk = want - total;
        IOReturn kr = (*handle->interface)->ReadPipeTO(
            handle->interface,
            handle->bulk_in_pipe,
            dst + total,
            &chunk,
            timeout_ms,
            timeout_ms
        );
        if (kr != kIOReturnSuccess) {
            *inout_len = total;
            return (int)kr;
        }
        if (chunk == 0) break;
        total += chunk;
    }
    *inout_len = total;
    return (total == want) ? 0 : -2;
}

typedef struct {
    volatile int done;
    IOReturn status;
    uint32_t transferred;
    CFRunLoopRef rl;
} ds785w_intr_ctx_t;

static void ds785w_intr_callback(void *refcon, IOReturn result, void *arg0) {
    ds785w_intr_ctx_t *ctx = (ds785w_intr_ctx_t *)refcon;
    if (!ctx) return;
    ctx->status = result;
    ctx->transferred = (uint32_t)(uintptr_t)arg0;
    ctx->done = 1;
    if (ctx->rl) {
        CFRunLoopStop(ctx->rl);
    }
}

int ds785w_usb_has_interrupt_pipe(ds785w_usb_handle_t *handle) {
    return (handle && handle->interface && handle->interrupt_in_pipe != 0 && handle->interrupt_async_source != NULL) ? 1 : 0;
}

int ds785w_usb_read_interrupt(
    ds785w_usb_handle_t *handle,
    void *buf,
    uint32_t *inout_len,
    uint32_t timeout_ms
) {
    if (!handle || !handle->interface || !buf || !inout_len) return -1;
    uint32_t cap = *inout_len;
    *inout_len = 0;
    if (handle->interrupt_in_pipe == 0 || !handle->interrupt_async_source || cap == 0) {
        return 1; // No interrupt endpoint available; behave as clean no-event timeout
    }

    CFStringRef mode = CFSTR("com.ds785w.usb.interrupt");
    CFRunLoopRef rl = CFRunLoopGetCurrent();
    CFRunLoopAddSource(rl, handle->interrupt_async_source, mode);

    uint8_t tmp[64];
    memset(tmp, 0, sizeof(tmp));
    UInt32 req_sz = handle->interrupt_max_pkt;
    if (req_sz < 8) req_sz = 8;
    if (req_sz > sizeof(tmp)) req_sz = sizeof(tmp);

    ds785w_intr_ctx_t ctx;
    ctx.done = 0;
    ctx.status = kIOReturnAborted;
    ctx.transferred = 0;
    ctx.rl = rl;

    IOReturn kr = (*handle->interface)->ReadPipeAsync(
        handle->interface,
        handle->interrupt_in_pipe,
        tmp,
        req_sz,
        ds785w_intr_callback,
        &ctx
    );
    if (kr != kIOReturnSuccess) {
        CFRunLoopRemoveSource(rl, handle->interrupt_async_source, mode);
        return (int)kr;
    }

    CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + ((double)timeout_ms / 1000.0);
    while (!ctx.done) {
        CFAbsoluteTime remaining = deadline - CFAbsoluteTimeGetCurrent();
        if (remaining <= 0.0) break;
        CFRunLoopRunInMode(mode, remaining, true);
    }

    if (!ctx.done) {
        (*handle->interface)->AbortPipe(handle->interface, handle->interrupt_in_pipe);
        for (int drain = 0; drain < 6 && !ctx.done; drain++) {
            CFRunLoopRunInMode(mode, 0.05, true);
        }
    }

    CFRunLoopRemoveSource(rl, handle->interrupt_async_source, mode);

    if (ctx.done && ctx.status == kIOReturnSuccess && ctx.transferred > 0) {
        uint32_t copy_len = ctx.transferred < cap ? ctx.transferred : cap;
        memcpy(buf, tmp, copy_len);
        *inout_len = copy_len;
        return 0;
    }
    if (!ctx.done || ctx.status == kIOReturnAborted || ctx.status == kIOUSBTransactionTimeout) {
        *inout_len = 0;
        return 1;
    }
    return (int)ctx.status;
}

void ds785w_usb_close(ds785w_usb_handle_t *handle) {
    if (!handle) return;
    // Note: Per macOS 11+ Apple Silicon XHCI behavior, do NOT send CLEAR_FEATURE(ENDPOINT_HALT) on normal close.
    if (handle->interface) {
        if (handle->interrupt_in_pipe != 0) {
            (*handle->interface)->AbortPipe(handle->interface, handle->interrupt_in_pipe);
        }
        if (handle->interrupt_async_source) {
            CFRelease(handle->interrupt_async_source);
            handle->interrupt_async_source = NULL;
        }
        (*handle->interface)->USBInterfaceClose(handle->interface);
        (*handle->interface)->Release(handle->interface);
        handle->interface = NULL;
    }
    if (handle->device) {
        if (handle->device_opened) {
            (*handle->device)->USBDeviceClose(handle->device);
        }
        (*handle->device)->Release(handle->device);
        handle->device = NULL;
    }
    free(handle);
}
