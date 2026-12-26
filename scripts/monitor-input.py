"""Give some keyboards and mice to the game on nix-server's monitor only.

monitor-game runs Steam in a gamescope window on the DisplayPort monitor, inside
the TV's own Plasma session. That session has one keyboard focus, and it stays with
the TV, so the remotes keep working there. This script takes the keyboard and mouse
away from Plasma (EVIOCGRAB: nothing else sees their events) and hands every event to
gamescope through its input socket (libei), which doesn't care about focus.

Devices can come and go (they sleep): each is grabbed when it shows up, once no key is
held, so Plasma never misses a key release. When this script stops, they go back to
Plasma. Ctrl+Alt+Backspace runs --stop-command, the way out of a hung game.

Gamepads are left alone: Steam reads those itself. A Steam Controller also poses as a
keyboard and mouse whenever Steam isn't using it as a gamepad, and that part is taken.

Plasma's mouse settings don't apply here either, so the speed has its own keys:
Ctrl+Alt+= is faster, Ctrl+Alt+- slower and Ctrl+Alt+0 back to normal. --speed-file
remembers it for next time.

Usage: monitor-input --libei libei.so.1 --socket PATH --stop-command CMD --speed-file PATH
           --device 0005:046d --device '*:28de'    (bus:vendor, as in sysfs)
"""

import argparse
import asyncio
import ctypes
import fnmatch
import os
import shlex
import subprocess
import sys

import evdev
from evdev import ecodes as e

# enum values from libei.h (stable ABI)
EV_DISCONNECT, EV_SEAT_ADDED = 2, 3
EV_DEVICE_REMOVED, EV_DEVICE_PAUSED, EV_DEVICE_RESUMED = 6, 7, 8
CAPS = [1 << 0, 1 << 2, 1 << 4, 1 << 5]  # pointer, keyboard, scroll, button

CTRL = {e.KEY_LEFTCTRL, e.KEY_RIGHTCTRL}
ALT = {e.KEY_LEFTALT, e.KEY_RIGHTALT}
SPEED_KEYS = {  # with Ctrl+Alt: what the mouse speed is multiplied by, None resets it
    e.KEY_EQUAL: 1.1,
    e.KEY_KPPLUS: 1.1,
    e.KEY_MINUS: 1 / 1.1,
    e.KEY_KPMINUS: 1 / 1.1,
    e.KEY_0: None,
}


def log(msg):
    print(msg, flush=True)


class Gamescope:
    """A libei sender connected to gamescope's input socket."""

    def __init__(self, library, socket):
        self.lib = lib = ctypes.CDLL(library)
        ptr, i32, u32 = ctypes.c_void_p, ctypes.c_int32, ctypes.c_uint32
        for name, res, args in [
            ("ei_new_sender", ptr, [ptr]),
            ("ei_configure_name", None, [ptr, ctypes.c_char_p]),
            ("ei_setup_backend_socket", ctypes.c_int, [ptr, ctypes.c_char_p]),
            ("ei_get_fd", ctypes.c_int, [ptr]),
            ("ei_dispatch", None, [ptr]),
            ("ei_get_event", ptr, [ptr]),
            ("ei_event_get_type", ctypes.c_int, [ptr]),
            ("ei_event_get_seat", ptr, [ptr]),
            ("ei_event_get_device", ptr, [ptr]),
            ("ei_event_unref", ptr, [ptr]),
            ("ei_now", ctypes.c_uint64, [ptr]),
            ("ei_device_start_emulating", None, [ptr, u32]),
            ("ei_device_pointer_motion", None, [ptr, ctypes.c_double, ctypes.c_double]),
            ("ei_device_button_button", None, [ptr, u32, ctypes.c_bool]),
            ("ei_device_scroll_discrete", None, [ptr, i32, i32]),
            ("ei_device_keyboard_key", None, [ptr, u32, ctypes.c_bool]),
            ("ei_device_frame", None, [ptr, ctypes.c_uint64]),
        ]:
            fn = getattr(lib, name)
            fn.restype, fn.argtypes = res, args
        self.device = None
        self.sequence = 0
        self.ei = lib.ei_new_sender(None)
        lib.ei_configure_name(self.ei, b"monitor-input")
        rc = lib.ei_setup_backend_socket(self.ei, socket.encode())
        if rc:
            sys.exit(f"can't connect to {socket}: {os.strerror(-rc)}")
        self.fd = lib.ei_get_fd(self.ei)

    def dispatch(self):
        """Handle what gamescope sent. False once it has gone away."""
        lib = self.lib
        lib.ei_dispatch(self.ei)
        alive = True
        while event := lib.ei_get_event(self.ei):
            kind = lib.ei_event_get_type(event)
            if kind == EV_SEAT_ADDED:
                # Variadic, ending in NULL
                lib.ei_seat_bind_capabilities(
                    ctypes.c_void_p(lib.ei_event_get_seat(event)),
                    *[ctypes.c_int(cap) for cap in CAPS],
                    ctypes.c_void_p(None),
                )
            elif kind == EV_DEVICE_RESUMED:
                self.device = lib.ei_event_get_device(event)
                self.sequence += 1
                lib.ei_device_start_emulating(self.device, self.sequence)
                log("connected to gamescope")
            elif kind in (EV_DEVICE_PAUSED, EV_DEVICE_REMOVED):
                self.device = None
            elif kind == EV_DISCONNECT:
                self.device = None
                alive = False
            lib.ei_event_unref(event)
        return alive

    def frame(self):
        self.lib.ei_device_frame(self.device, self.lib.ei_now(self.ei))

    def key(self, code, pressed):
        if self.device:
            if e.BTN_MISC <= code < e.KEY_OK:
                self.lib.ei_device_button_button(self.device, code, pressed)
            else:
                self.lib.ei_device_keyboard_key(self.device, code, pressed)
            self.frame()

    def motion(self, dx, dy):
        if self.device:
            self.lib.ei_device_pointer_motion(self.device, dx, dy)
            self.frame()

    def scroll(self, dx, dy):
        if self.device:
            self.lib.ei_device_scroll_discrete(self.device, dx, dy)
            self.frame()


class Speed:
    """The mouse speed, kept in a file."""

    def __init__(self, path):
        self.path = path
        self.value = 1.0
        try:
            with open(path) as f:
                self.set(float(f.read()))
        except FileNotFoundError:
            pass
        except (OSError, ValueError) as err:
            log(f"ignoring {path}: {err}")

    def set(self, value):
        self.value = min(max(value, 0.1), 10.0)
        log(f"mouse speed: {self.value:.2f}")

    def change(self, factor):
        self.set(self.value * factor if factor else 1.0)
        try:
            os.makedirs(os.path.dirname(self.path), exist_ok=True)
            with open(self.path, "w") as f:
                f.write(f"{self.value:.3f}\n")
        except OSError as err:
            log(f"can't save the mouse speed: {err}")


class Router:
    def __init__(self, gamescope, stop, speed):
        self.gamescope = gamescope
        self.stop = stop
        self.speed = speed
        self.pressed = {}  # code -> how many devices hold it
        self.swallowed = set()  # speed keys the game didn't get

    def key(self, code, value):
        if value == 2:  # autorepeat: gamescope's clients repeat for themselves
            return
        count = self.pressed.get(code, 0) + (1 if value else -1)
        if count <= 0:
            self.pressed.pop(code, None)
        else:
            self.pressed[code] = count
        chord = value and CTRL & self.pressed.keys() and ALT & self.pressed.keys()
        if chord and code in SPEED_KEYS:
            self.swallowed.add(code)
            self.speed.change(SPEED_KEYS[code])
            return
        if code in self.swallowed:
            if count <= 0:
                self.swallowed.discard(code)
            return
        if (value and count == 1) or (not value and count == 0):
            self.gamescope.key(code, bool(value))
        if chord and code == e.KEY_BACKSPACE:
            log("Ctrl+Alt+Backspace: stopping")
            self.stop()

    async def read(self, dev):
        """Forward one grabbed device until it goes away."""
        held = set()
        hires = e.REL_WHEEL_HI_RES in dev.capabilities().get(e.EV_REL, [])
        wheel = e.REL_WHEEL_HI_RES if hires else e.REL_WHEEL
        hwheel = e.REL_HWHEEL_HI_RES if hires else e.REL_HWHEEL
        step = 1 if hires else 120
        dx = dy = sx = sy = 0
        try:
            async for ev in dev.async_read_loop():
                if ev.type == e.EV_KEY:
                    (held.add if ev.value else held.discard)(ev.code)
                    self.key(ev.code, ev.value)
                elif ev.type == e.EV_REL:
                    if ev.code == e.REL_X:
                        dx += ev.value
                    elif ev.code == e.REL_Y:
                        dy += ev.value
                    elif ev.code == wheel:
                        sy -= ev.value * step  # evdev counts up, libei down
                    elif ev.code == hwheel:
                        sx += ev.value * step
                elif ev.type == e.EV_SYN:
                    if dx or dy:
                        self.gamescope.motion(dx * self.speed.value, dy * self.speed.value)
                    if sx or sy:
                        self.gamescope.scroll(sx, sy)
                    dx = dy = sx = sy = 0
        except OSError:
            pass
        finally:
            for code in held:
                self.key(code, 0)
            log(f"went away: {dev.name} ({dev.path})")
            dev.close()


def wanted(path, patterns):
    """Whether this is a keyboard or mouse that matches a bus:vendor pattern. Asks
    sysfs: opening and closing every device to find out could hold up the mouse."""
    device = f"/sys/class/input/{os.path.basename(path)}/device"

    def attr(name):
        with open(f"{device}/{name}") as f:
            return f.read().strip()

    try:
        ident = f"{attr('id/bustype')}:{attr('id/vendor')}"
        moves = attr("capabilities/rel") != "0"
        # 64-bit words, highest first; the last one has the ordinary keys
        types = int(attr("capabilities/key").split()[-1], 16) >> e.KEY_ENTER & 1
    except OSError:
        return False
    return bool(moves or types) and any(fnmatch.fnmatch(ident, p) for p in patterns)


async def watch(router, patterns):
    """Grab the matching keyboards and mice, picking up reconnects."""
    reading = {}
    while True:
        for path in evdev.list_devices():
            if path in reading and not reading[path].done():
                continue
            if not wanted(path, patterns):
                continue
            try:
                dev = evdev.InputDevice(path)
            except OSError:
                continue
            if not dev.active_keys():
                try:
                    dev.grab()
                except OSError as err:
                    log(f"can't grab {dev.name} ({path}): {err}")
                    dev.close()
                    continue
                log(f"grabbed {dev.name} ({path})")
                reading[path] = asyncio.create_task(router.read(dev))
            else:
                dev.close()
        await asyncio.sleep(1)


async def main(args):
    gamescope = Gamescope(args.libei, args.socket)
    router = Router(
        gamescope,
        lambda: subprocess.Popen(shlex.split(args.stop_command)),
        Speed(args.speed_file),
    )
    gone = asyncio.Event()

    def readable():
        if not gamescope.dispatch():
            gone.set()

    asyncio.get_running_loop().add_reader(gamescope.fd, readable)
    watcher = asyncio.create_task(watch(router, args.device))
    await gone.wait()
    log("gamescope went away")
    watcher.cancel()


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--libei", required=True, help="path of libei.so.1")
    ap.add_argument("--socket", required=True, help="gamescope's input socket")
    ap.add_argument("--device", required=True, action="append", help="bus:vendor in hex, * for any")
    ap.add_argument("--stop-command", required=True, help="what Ctrl+Alt+Backspace runs")
    ap.add_argument("--speed-file", required=True, help="where the mouse speed is kept")
    asyncio.run(main(ap.parse_args()))
