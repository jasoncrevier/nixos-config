{
  writeShellApplication,
  coreutils,
  util-linux,
}:

# Talks to the living-room LG 42LK450 over its RS-232C port: FTDI USB-serial adapter
# -> DB9 null modem -> the TV. The TV's Set ID is 01; commands go to ID 00, which every
# set answers. Replies look like "a 01 OK01x" (command letter, set ID, OK/NG + data).
#
#   lg-tv status          prints on/off/unknown, exits 0/1/2 (unknown = no reply)
#   lg-tv on | off        powers the TV on or off, prints the reply
#   lg-tv vol-up | vol-down | mute
#                         one step of volume, or mute on/off (the TV remote's own key
#                         codes, so the TV shows its volume bar); prints the reply
#   lg-tv vol <0-100>     sets the volume
#   lg-tv raw 'kf 00 ff'  sends any command, prints the reply (this one: volume)
#
# The port is /dev/lg-tv (a udev symlink, see nix-server-configuration.nix); set
# LG_TV_DEV to use another. Callers take turns through a flock on the port itself.
writeShellApplication {
  name = "lg-tv";
  runtimeInputs = [
    coreutils # stty
    util-linux # flock
  ];
  text = ''
    dev=''${LG_TV_DEV:-/dev/lg-tv}

    usage() {
      echo "usage: lg-tv status | on | off | vol-up | vol-down | mute | vol <0-100> | raw '<cmd> <id> <data>'" >&2
      exit 64
    }

    # Send one command and print its reply without the trailing x ("a 01 OK01").
    # Fails if the TV doesn't answer within a second.
    send() {
      # stty opens the port non-blocking, so set clocal before the blocking open below
      stty -F "$dev" 9600 cs8 -cstopb -parenb raw -echo -crtscts clocal -hupcl || return 1
      exec 3<>"$dev" || return 1
      flock -w 5 3 || return 1
      # Drop anything left over from an earlier, abandoned command
      while read -r -t 0.05 -n 64 -u 3 _; do :; done
      printf '%s\r' "$1" >&3
      local reply status=0
      IFS= read -r -t 1 -d x -u 3 reply || status=$?
      exec 3>&-
      if [ "$status" -ne 0 ]; then
        return 1
      fi
      printf '%s\n' "$reply"
    }

    [ $# -ge 1 ] || usage
    case $1 in
      status)
        if ! reply=$(send "ka 00 ff"); then
          echo unknown
          exit 2
        fi
        case $reply in
          *OK01) echo on ;;
          *OK00)
            echo off
            exit 1
            ;;
          *)
            echo "unknown ($reply)"
            exit 2
            ;;
        esac
        ;;
      on | off)
        data=00
        [ "$1" = on ] && data=01
        if ! reply=$(send "ka 00 $data"); then
          echo "no reply from the TV" >&2
          exit 2
        fi
        echo "$reply"
        case $reply in
          *OK*) ;;
          *) exit 1 ;;
        esac
        ;;
      vol-up | vol-down | mute)
        case $1 in
          vol-up) key=02 ;;
          vol-down) key=03 ;;
          *) key=09 ;;
        esac
        if ! reply=$(send "mc 00 $key"); then
          echo "no reply from the TV" >&2
          exit 2
        fi
        echo "$reply"
        case $reply in
          *OK*) ;;
          *) exit 1 ;;
        esac
        ;;
      vol)
        if [ $# -ne 2 ] || ! [[ $2 =~ ^[0-9]+$ ]] || [ "$2" -gt 100 ]; then
          usage
        fi
        if ! reply=$(send "$(printf 'kf 00 %02x' "$2")"); then
          echo "no reply from the TV" >&2
          exit 2
        fi
        echo "$reply"
        case $reply in
          *OK*) ;;
          *) exit 1 ;;
        esac
        ;;
      raw)
        [ $# -eq 2 ] || usage
        if ! send "$2"; then
          echo "no reply from the TV" >&2
          exit 2
        fi
        ;;
      *) usage ;;
    esac
  '';
}
