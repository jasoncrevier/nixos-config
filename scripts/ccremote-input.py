"""Long-press the Chromecast remote's Input button to run a command.

On nix-server the command is tv-close-apps, so a long press closes every app
before Power turns the TV off (Power goes to the TV over IR only, so nix-server
never sees it).

The hwdb remaps Input (Media Select TV, c0089) to KEY_PROG4, which nothing
binds, and a udev rule gives the seat user (tv) read access to just this
remote's event node. Plasma shortcuts only fire on press, so this reads the
key itself: held for HOLD seconds, it runs COMMAND. A short press does nothing.

Usage: ccremote-input --command CMD [--hold 0.8] [--key KEY_PROG4]
"""

import argparse
import asyncio
import subprocess

import evdev
from evdev import ecodes

DEVICE_NAME = "Chromecast Remote"


async def watch(dev, key, hold, command):
    timer = None
    running = None

    async def fire():
        nonlocal running
        await asyncio.sleep(hold)
        if running and running.poll() is None:
            print("long press: still running, ignored", flush=True)
            return
        print(f"long press: running {command}", flush=True)
        running = subprocess.Popen([command])

    async for ev in dev.async_read_loop():
        if ev.type != ecodes.EV_KEY or ev.code != key:
            continue
        if ev.value == 1:
            if timer:
                timer.cancel()
            timer = asyncio.create_task(fire())
        elif ev.value == 0 and timer:
            timer.cancel()
            timer = None


def find_device():
    for path in evdev.list_devices():
        try:
            d = evdev.InputDevice(path)
        except OSError:
            continue
        if d.name == DEVICE_NAME:
            return d
        d.close()
    return None


async def main_loop(key, hold, command):
    while True:
        dev = find_device()
        if dev is None:
            await asyncio.sleep(3)
            continue
        print(f"watching {dev.path}", flush=True)
        try:
            await watch(dev, key, hold, command)
        except OSError:
            print("remote went away", flush=True)
        finally:
            dev.close()
        await asyncio.sleep(1)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--command", required=True, help="what a long press runs")
    ap.add_argument("--hold", type=float, default=0.8, help="seconds to hold")
    ap.add_argument("--key", default="KEY_PROG4")
    args = ap.parse_args()
    asyncio.run(main_loop(ecodes.ecodes[args.key], args.hold, args.command))


main()
