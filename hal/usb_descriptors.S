// USB CDC-ACM descriptor set for the MUSB device-mode stack (#58 Phase 2).
//
// These tables are the part of a device-mode implementation that the USB 2.0
// and CDC 1.1 specs pin down completely, so they can be written and verified
// without silicon. The EP0 control-transfer engine consuming them is
// hal/usb_ep0.S (validated against a fake HDRC regfile); bulk endpoint
// programming and PHY/clock unlock are still outstanding —
// see docs/hardware/usb-scoping.md.
//
// Shape: one configuration, two interfaces.
//   IF0  Communications Class (CDC), subclass ACM:
//        EP1 IN  interrupt, 16 B, notification/SerialState
//   IF1  Data Class:
//        EP2 OUT bulk (host -> device), 64 B
//        EP3 IN  bulk (device -> host), 64 B
//
// Identifiers: VID 0x1209 / PID 0x0001 is the pid.codes free-for-prototypes
// pair; replace both if the project ever obtains its own allocation.
//
// The tables live in their own .rodata subsection so the host-side checker
// (tools/check_usb_descriptors.py) can extract exactly these bytes with
// objcopy --only-section=.rodata.usbdescr, independent of the rest of the
// image. Keep usb_cdc_device_desc first and usb_cdc_config_desc second: the
// checker relies on the 18-byte device descriptor followed by wTotalLength
// bytes of configuration set.

.equ USB_VID,        0x1209
.equ USB_PID,        0x0001
.equ USB_BCD_DEVICE, 0x0100
.equ USB_MPS0,       64
.equ USB_CONFIG_TOTAL, 67          // 9 + 9 + 5 + 5 + 4 + 5 + 9 + 7 + 7 + 7

.section .rodata.usbdescr, "a", %progbits
.balign 4

// ---- Device descriptor: 18 bytes ---------------------------------------
.global usb_cdc_device_desc
usb_cdc_device_desc:
    .byte 18, 0x01                 // bLength, DEVICE
    .hword 0x0200                  // bcdUSB 2.0
    .byte 0x02, 0x00, 0x00         // class CDC, subclass 0, protocol 0
    .byte USB_MPS0                 // bMaxPacketSize0
    .hword USB_VID                 // idVendor
    .hword USB_PID                 // idProduct
    .hword USB_BCD_DEVICE          // bcdDevice
    .byte 1, 2, 3                  // iManufacturer, iProduct, iSerialNumber
    .byte 1                        // bNumConfigurations

// ---- Configuration set: 67 bytes ---------------------------------------
.global usb_cdc_config_desc
usb_cdc_config_desc:
    // Configuration
    .byte 9, 0x02
    .hword USB_CONFIG_TOTAL        // wTotalLength
    .byte 2, 1, 0, 0x80            // bNumInterfaces, bConfigValue, iConfig,
                                   // bmAttributes (bus powered)
    .byte 50                       // bMaxPower: 100 mA

    // Interface 0: CDC / ACM control
    .byte 9, 0x04, 0, 0, 1, 0x02, 0x02, 0x01, 0

    // CDC Header functional descriptor
    .byte 5, 0x24, 0x00
    .hword 0x0110                  // bcdCDC 1.10
    // CDC Call Management
    .byte 5, 0x24, 0x01, 0x00, 1   // bmCapabilities 0, data interface 1
    // CDC Abstract Control Management
    .byte 4, 0x24, 0x02, 0x02      // supports line coding + SerialState
    // CDC Union
    .byte 5, 0x24, 0x06, 0, 1      // control IF0, subordinate IF1

    // Interface 1: CDC data
    .byte 9, 0x04, 1, 0, 2, 0x0A, 0x00, 0x00, 0

    // EP1 IN: interrupt notification
    .byte 7, 0x05, 0x81, 0x03
    .hword 16
    .byte 16                       // bInterval: 16 frames
    // EP2 OUT: bulk data host -> device
    .byte 7, 0x05, 0x02, 0x02
    .hword 64
    .byte 0
    // EP3 IN: bulk data device -> host
    .byte 7, 0x05, 0x82, 0x02
    .hword 64
    .byte 0

// ---- String descriptors -------------------------------------------------
// LangID table (US English) then three UTF-16LE strings.
.global usb_cdc_string_lang
usb_cdc_string_lang:
    .byte 4, 0x03, 0x09, 0x04

.global usb_cdc_string_mfr
usb_cdc_string_mfr:
    .byte 14, 0x03                 // 2 + 6 chars * 2
    .hword 'A', 'I', 'N', 'A', 'O', 'S'

.global usb_cdc_string_product
usb_cdc_string_product:
    .byte 30, 0x03                 // 2 + 14 chars * 2
    .hword 'A', 'I', 'N', 'A', 'O', 'S', ' ', 'C', 'D', 'C', '-', 'A', 'C', 'M'

.global usb_cdc_string_serial
usb_cdc_string_serial:
    .byte 10, 0x03                 // 2 + 4 chars * 2
    .hword '0', '0', '0', '1'
