#ifndef DS785W_USB_H
#define DS785W_USB_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint32_t location_id;
    char product_name[128];
} ds785w_usb_device_info_t;

typedef struct ds785w_usb_handle ds785w_usb_handle_t;

int ds785w_usb_list_devices(
    uint16_t vendor_id,
    uint16_t product_id,
    ds785w_usb_device_info_t *out_list,
    int max_count
);

ds785w_usb_handle_t *ds785w_usb_open(
    uint16_t vendor_id,
    uint16_t product_id,
    uint32_t location_id,
    int *out_err
);

int ds785w_usb_write(
    ds785w_usb_handle_t *handle,
    const void *buf,
    uint32_t len,
    uint32_t timeout_ms
);

int ds785w_usb_read(
    ds785w_usb_handle_t *handle,
    void *buf,
    uint32_t *inout_len,
    uint32_t timeout_ms
);

int ds785w_usb_has_interrupt_pipe(ds785w_usb_handle_t *handle);

/// Performs an interrupt IN read on the USB interrupt endpoint using IOKit async runloop.
/// Returns 0 when an interrupt packet was received (*inout_len updated),
/// 1 on clean timeout (*inout_len set to 0), or a negative/IOReturn error code on failure.
int ds785w_usb_read_interrupt(
    ds785w_usb_handle_t *handle,
    void *buf,
    uint32_t *inout_len,
    uint32_t timeout_ms
);

void ds785w_usb_close(ds785w_usb_handle_t *handle);

#ifdef __cplusplus
}
#endif

#endif /* DS785W_USB_H */
