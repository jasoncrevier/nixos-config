"""Make the Chromecast remote's mic button send a key.

Out of the box the mic button sends no HID key. It talks to the host over the
Android TV Voice service instead, and what it does depends on the protocol
version the host announces with GET_CAPS on ab5e0002:

- no GET_CAPS: a press streams audio (04 03 02 <n> on ab5e0004, then audio on
  ab5e0003), still no key
- GET_CAPS v0.4: the mic goes silent
- GET_CAPS v1.0 (the Google TV way): a press sends 08 (START_SEARCH) on
  ab5e0004 AND a HID AC Search report, which the hwdb maps to Compose, the key
  the Bigscreen task overview is bound to

So this only announces v1.0 every time the remote connects and keeps the
control notification subscribed; the key press itself comes through HID.

Runs in tv's session; attaches whenever BlueZ has the remote connected.

Usage: ccremote-mic [--address AA:BB:...] [--verbose]
"""

import argparse
import asyncio
import time

from bleak import BleakClient
from bleak.backends.device import BLEDevice
from dbus_fast import BusType
from dbus_fast.aio import MessageBus

WRITE = "ab5e0002-5a21-4f05-bc7d-af01f617b664"
CONTROL = "ab5e0004-5a21-4f05-bc7d-af01f617b664"
# GET_CAPS: version 1.0, codecs 0x0003, interaction model 0x0001
GET_CAPS_V1 = bytes([0x0A, 0x01, 0x00, 0x00, 0x03, 0x00, 0x01])
DEFAULT_ADDRESS = "E4:E1:12:96:3A:6D"


def bluez_path(address):
    return "/org/bluez/hci0/dev_" + address.upper().replace(":", "_")


async def is_connected(bus, path):
    try:
        intro = await bus.introspect("org.bluez", path)
        dev = bus.get_proxy_object("org.bluez", path, intro).get_interface("org.bluez.Device1")
        return await dev.get_connected()
    except Exception:
        return False


def log(*args):
    print(time.strftime("%T"), *args, flush=True)


async def run(address, verbose):
    def on_control(_char, data: bytearray):
        if verbose:
            log("control", bytes(data).hex())

    path = bluez_path(address)
    bus = await MessageBus(bus_type=BusType.SYSTEM).connect()
    while True:
        # Only attach once the remote has reconnected itself (any button wakes it):
        # asking BlueZ to connect to a sleeping remote just fails and can get in the
        # way of its own HID reconnect
        while not await is_connected(bus, path):
            await asyncio.sleep(2)
        disconnected = asyncio.Event()
        try:
            async with BleakClient(
                BLEDevice(address, None, {"path": path, "props": None}),
                timeout=20.0,
                disconnected_callback=lambda _c: disconnected.set(),
            ) as client:
                await client.start_notify(CONTROL, on_control)
                await client.write_gatt_char(WRITE, GET_CAPS_V1, response=False)
                log(f"announced ATV Voice v1.0 to {address}")
                await disconnected.wait()
                log("remote disconnected")
        except Exception as e:
            log(f"not attached ({e}); retrying")
        await asyncio.sleep(5)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--address", default=DEFAULT_ADDRESS)
    ap.add_argument("--verbose", action="store_true", help="print every control notification")
    args = ap.parse_args()
    asyncio.run(run(args.address, args.verbose))


main()
