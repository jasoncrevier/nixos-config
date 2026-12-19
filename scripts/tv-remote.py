"""Both TV remotes drive the LG TV itself, over its RS-232 port.

Power turns the TV on, or, if it's on, turns it off and closes every app.
Vol+/Vol-/Mute step the TV's own volume and toggle its mute (LG remote-key
codes over RS-232, so the TV shows its own volume bar); Plasma's output stays
at 100%. The TV turning off any other way (its own remote, auto-off) also
closes every app, so nothing keeps playing to a dark screen.

The hwdb in nix-server-configuration.nix moves these buttons, on the air mouse
and the Chromecast remote alike, to keys nothing else binds (F14-F17), and a
udev rule gives the seat user (tv) read access to both remotes' event nodes.

Port protocol: "<cmd> 00 <data>\\r" in, "<c> 01 OK<data>x" back, 9600 8N1.
lg-tv (pkgs/lg-tv.nix) speaks the same; both take turns through a flock on the
port.

Usage: tv-remote --close-command CMD [--port /dev/lg-tv]
"""

import argparse
import asyncio
import fcntl
import os
import select
import termios
import time

import evdev
from evdev import ecodes

REMOTES = {(0x1915, 0x1025), (0x18D1, 0x9450)}  # air mouse dongle, Chromecast remote
KEY_POWER = ecodes.KEY_F17
VOLUME = {
    ecodes.KEY_F14: "mc 00 02",  # LG remote key: volume up
    ecodes.KEY_F15: "mc 00 03",  # volume down
    ecodes.KEY_F16: "mc 00 09",  # mute (toggle)
}
HOLD = 0.5  # seconds a volume button is held before it repeats
REPEAT = 0.15  # seconds between volume steps while it is held
POLL = 3  # seconds between power checks
SETTLE = 15  # seconds after a power command when no reply means "still switching"


def log(msg):
    print(msg, flush=True)


class TV:
    def __init__(self, port):
        self.port = port
        self.lock = asyncio.Lock()

    def _send(self, cmd):
        """Send one command; return the reply without its x, or None."""
        try:
            fd = os.open(self.port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        except OSError:
            return None
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            # raw 9600 8N1, no flow control, modem lines ignored
            cc = termios.tcgetattr(fd)[6]
            cc[termios.VMIN], cc[termios.VTIME] = 0, 0
            termios.tcsetattr(fd, termios.TCSANOW, [
                0, 0, termios.CS8 | termios.CREAD | termios.CLOCAL, 0,
                termios.B9600, termios.B9600, cc,
            ])
            termios.tcflush(fd, termios.TCIFLUSH)
            os.write(fd, (cmd + "\r").encode())
            reply = b""
            deadline = time.monotonic() + 1
            while not reply.endswith(b"x"):
                left = deadline - time.monotonic()
                if left <= 0 or not select.select([fd], [], [], left)[0]:
                    return None
                reply += os.read(fd, 64)
            return reply[:-1].decode(errors="replace").strip()
        except OSError:
            return None
        finally:
            os.close(fd)

    async def send(self, cmd):
        async with self.lock:
            return await asyncio.to_thread(self._send, cmd)

    async def status(self):
        reply = await self.send("ka 00 ff") or ""
        if reply.endswith("OK01"):
            return "on"
        if reply.endswith("OK00"):
            return "off"
        return "unknown"


class Controller:
    def __init__(self, tv, close_command):
        self.tv = tv
        self.close_command = close_command
        self.last = "unknown"  # last confirmed power state
        self.offs = 0  # off replies in a row since the last on
        self.last_power = 0.0  # when Power last sent a command
        self.power_busy = False
        self.volume_busy = False
        self.closing = None

    def close_apps(self):
        if self.closing and not self.closing.done():
            return

        async def run():
            log(f"closing apps: {self.close_command}")
            proc = await asyncio.create_subprocess_exec(self.close_command)
            if await proc.wait():
                log("closing apps failed")

        self.closing = asyncio.create_task(run())

    async def poll(self):
        """Close every app when the TV goes from on to off by itself.

        Off has to show twice in a row after a confirmed on; no reply keeps the
        last state; nothing runs at startup.
        """
        seen = None
        while True:
            if not self.power_busy:
                state = await self.tv.status()
                if state != seen:
                    log(f"TV: {state}")
                    seen = state
                if state == "on":
                    self.last, self.offs = "on", 0
                elif state == "off":
                    if self.last == "on":
                        self.offs += 1
                        if self.offs >= 2:
                            log("TV turned off")
                            self.last, self.offs = "off", 0
                            self.close_apps()
                    else:
                        self.last = "off"
                else:
                    self.offs = 0
            await asyncio.sleep(POLL)

    async def power(self):
        if self.power_busy:
            return
        self.power_busy = True
        try:
            state = await self.tv.status()
            recent = time.monotonic() - self.last_power < SETTLE
            if state == "on":
                # Off first, so the button answers at once; then close the apps
                log("Power: TV off, closing apps")
                self.last, self.offs = "off", 0
                await self.tv.send("ka 00 00")
                self.last_power = time.monotonic()
                self.close_apps()
            elif state == "off" or not recent:
                log("Power: TV on")
                await self.tv.send("ka 00 01")
                self.last_power = time.monotonic()
            else:
                log("Power: TV still switching, ignored")
        finally:
            self.power_busy = False

    async def volume(self, cmd):
        if self.volume_busy:
            return
        self.volume_busy = True
        try:
            await self.tv.send(cmd)
        finally:
            self.volume_busy = False


async def read_remote(dev, ctl):
    # The remotes don't autorepeat (no EV_REP), so a held volume button repeats here
    held = {}

    async def repeat(cmd):
        await asyncio.sleep(HOLD)
        while True:
            await ctl.volume(cmd)
            await asyncio.sleep(REPEAT)

    try:
        async for ev in dev.async_read_loop():
            if ev.type != ecodes.EV_KEY or ev.value == 2:
                continue
            if ev.code == KEY_POWER and ev.value == 1:
                asyncio.create_task(ctl.power())
            elif ev.code in VOLUME:
                if ev.code in held:
                    held.pop(ev.code).cancel()
                if ev.value == 1:
                    asyncio.create_task(ctl.volume(VOLUME[ev.code]))
                    if ev.code != ecodes.KEY_F16:
                        held[ev.code] = asyncio.create_task(repeat(VOLUME[ev.code]))
    except OSError:
        pass
    finally:
        for task in held.values():
            task.cancel()
        log(f"remote went away: {dev.path}")
        dev.close()


async def watch_remotes(ctl):
    """Read every event node of both remotes, picking up reconnects."""
    wanted = {KEY_POWER, *VOLUME}
    reading = {}
    while True:
        for path in evdev.list_devices():
            if path in reading and not reading[path].done():
                continue
            try:
                dev = evdev.InputDevice(path)
            except OSError:
                continue
            keys = set(dev.capabilities().get(ecodes.EV_KEY, []))
            if (dev.info.vendor, dev.info.product) in REMOTES and keys & wanted:
                log(f"reading {dev.name} ({path})")
                reading[path] = asyncio.create_task(read_remote(dev, ctl))
            else:
                dev.close()
        await asyncio.sleep(3)


async def full_volume():
    """Plasma's output stays at 100%: the TV's own volume is the one that moves."""
    for _ in range(10):
        try:
            a = await asyncio.create_subprocess_exec("wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", "1.0")
            b = await asyncio.create_subprocess_exec("wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "0")
            if await a.wait() == 0 and await b.wait() == 0:
                log("output volume set to 100%")
                return
        except OSError:
            pass
        await asyncio.sleep(3)
    log("couldn't set the output volume to 100%")


async def main(port, close_command):
    ctl = Controller(TV(port), close_command)
    await asyncio.gather(ctl.poll(), watch_remotes(ctl), full_volume())


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--close-command", required=True, help="closes every app")
    ap.add_argument("--port", default="/dev/lg-tv")
    args = ap.parse_args()
    asyncio.run(main(args.port, args.close_command))
