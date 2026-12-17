"""Program TV IR codes into a Chromecast / Google TV voice remote over BLE.

The remote's Power, Volume, Mute and Input buttons send IR to the TV once a
Google TV device has run "Set up remote buttons". Paired to a plain Linux box
they never get codes, so they only send Bluetooth. This writes the codes the
same way, through the remote's IR service (D343BFC0..C4).

Protocol and LG payloads from preetknight/pixel8-android-tv
(apps/tv_ir_setup: BleIrProgrammer.java, IrEncoder.java).

Usage: ccremote-ir lg [--only power|volup|voldown|mute|input] | reset   [--address AA:BB:...]
"""

import argparse
import asyncio
import sys

from bleak import BleakClient, BleakScanner
from bleak.backends.device import BLEDevice

BASE = "-5a21-4f05-bc7d-af01f617b664"
IR_SERVICE = "d343bfc0" + BASE
IR_PROG_CONTROL = "d343bfc1" + BASE
IR_KEY_ID = "d343bfc2" + BASE
IR_CODE = "d343bfc3" + BASE
IR_SUPPRESS = "d343bfc4" + BASE

# Android key codes the remote uses for its IR buttons
KEY_POWER = 26
KEY_VOL_UP = 24
KEY_VOL_DOWN = 25
KEY_MUTE = 164
KEY_TV_INPUT = 178


def u16(v):
    return bytes([(v >> 8) & 0xFF, v & 0xFF])


def nec(b0, b1, b2, b3):
    """32-bit NEC at 38 kHz, as Google's own LG payload (type 0x03: intro + repeat)."""
    intro = [0x0157, 0x00AB]
    total = 0x0157 + 0x00AB
    for b in (b0, b1, b2, b3):
        for bit in range(8):
            space = 0x0041 if (b >> bit) & 1 else 0x0016
            intro += [0x0016, space]
            total += 0x0016 + space
    intro += [0x0016, max(1200, 4104 - (total + 0x0016))]
    repeat = [0x0157, 0x0056, 0x0016, 0x0E60]
    out = bytes([0x03, 0x21]) + u16(380) + u16(len(intro) // 2) + u16(len(repeat) // 2)
    for c in intro + repeat:
        out += u16(c)
    return out


def nec8(addr, cmd):
    return nec(addr, ~addr & 0xFF, cmd, ~cmd & 0xFF)


KEY_NAMES = {
    "power": KEY_POWER,
    "volup": KEY_VOL_UP,
    "voldown": KEY_VOL_DOWN,
    "mute": KEY_MUTE,
    "input": KEY_TV_INPUT,
}

PROFILES = {
    # LG (NEC address 0x04): power 0x08, vol+ 0x02, vol- 0x03, mute 0x09, input 0x0B
    "lg": {
        KEY_POWER: nec8(0x04, 0x08),
        KEY_VOL_UP: nec8(0x04, 0x02),
        KEY_VOL_DOWN: nec8(0x04, 0x03),
        KEY_MUTE: nec8(0x04, 0x09),
        KEY_TV_INPUT: nec8(0x04, 0x0B),
    },
    # No codes: Power, Volume, Mute and Input go back to Bluetooth only
    "reset": {},
}


async def find_address():
    for d in await BleakScanner.discover(timeout=8.0):
        if d.name and "chromecast remote" in d.name.lower():
            return d.address
    sys.exit("No 'Chromecast Remote' found; press a button on it, or pass --address")


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("profile", choices=sorted(PROFILES))
    ap.add_argument("--address", help="the remote's Bluetooth address (bluetoothctl devices)")
    ap.add_argument("--only", choices=sorted(KEY_NAMES), default="power",
                    help="the one button to put on IR (default: power)")
    args = ap.parse_args()

    codes = PROFILES[args.profile]
    if codes:
        key = KEY_NAMES[args.only]
        codes = {key: codes[key]}
    address = args.address or await find_address()

    # A paired, connected remote doesn't advertise, so bleak's scan-then-connect
    # can't find it: hand it BlueZ's object for the device instead
    path = "/org/bluez/hci0/dev_" + address.upper().replace(":", "_")
    device = BLEDevice(address, None, {"path": path, "props": None})

    async with BleakClient(device, timeout=20.0) as client:
        if client.services.get_service(IR_SERVICE) is None:
            sys.exit("This remote has no IR service (d343bfc0)")

        async def write(uuid, data, label):
            print(f"{label} ({len(data)} B)")
            await client.write_gatt_char(uuid, data, response=True)
            await asyncio.sleep(0.5)

        # This remote (unlike the G10/G20) takes ONE key per programming session:
        # after a key's code it rejects any further key ID (ATT 0xFC), any rejected
        # write poisons the session, and a new start clears the saved key. So only
        # one button can be on IR at a time.
        await write(IR_PROG_CONTROL, b"\x01", "start programming")
        for key, code in codes.items():
            await write(IR_KEY_ID, u16(key), f"key {key}")
            await write(IR_CODE, code, f"code for key {key}")
        await write(IR_PROG_CONTROL, b"\x00", "save to the remote")
        if client.services.get_characteristic(IR_SUPPRESS) is not None:
            await write(IR_SUPPRESS, b"", "enable IR buttons")
    print("Done: try the button on the TV")


asyncio.run(main())
