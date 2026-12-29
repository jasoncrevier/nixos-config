# Tells a VPS when the home internet address changes. A service there lets only that
# address past its rate limits, and the ISP can change it at any time.
#
# Every 10 minutes grunt logs in over SSH, and the VPS reads the address from the connection
# itself. The key can do nothing else: the VPS's authorized_keys pins it to one script, which
# updates the address if it's new and prints "unchanged" or "changed OLD NEW".
#
# This repo is public, so the VPS is only named in grunt-secrets.yaml:
#   home_address_checkin_key          the SSH private key
#   home_address_checkin_known_hosts  one line, "address ssh-ed25519 AAAA…"; also says where to connect

{ config, pkgs, ... }:

let
  inherit (config.sops) secrets;

  checkin = pkgs.writeShellApplication {
    name = "home-address-checkin";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.openssh
    ];
    text = ''
      creds="$CREDENTIALS_DIRECTORY"
      failures="$STATE_DIRECTORY/failures"
      read -r host _ < "$creds/known_hosts"

      # -4: the whitelist holds an IPv4 address
      if ! result=$(ssh -4 -n -F /dev/null -i "$creds/key" \
        -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=30 \
        -o ServerAliveInterval=15 \
        -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$creds/known_hosts" \
        "ubuntu@$host"); then
        count=$(($(cat "$failures" 2> /dev/null || echo 0) + 1))
        echo "$count" > "$failures"
        echo "Check-in failed ($count in a row)" >&2
        # Reboots and short outages pass by themselves: fail, and so alert, once after an hour
        if [ "$count" -eq 6 ]; then exit 1; fi
        exit 0
      fi
      rm -f "$failures"
      echo "$result"

      if [[ "$result" == "changed "* ]]; then
        read -r _ old new <<< "$result"
        curl --fail --silent --show-error \
          --connect-timeout 30 --retry 10 --retry-delay 30 --retry-all-errors \
          -H "Authorization: Bearer $(cat "$creds/ntfy_token")" \
          -H "Title: Home internet address changed" \
          -H "Tags: house" \
          -d "It was $old and is now $new. The search whitelist has been updated." \
          "$(cat "$creds/ntfy_url")/${config.failureAlerts.topic}" > /dev/null
      fi
    '';
  };
in
{
  imports = [ ../nixos/failure-alerts.nix ];

  sops.secrets.home_address_checkin_key.sopsFile = ../grunt-secrets.yaml;
  sops.secrets.home_address_checkin_known_hosts.sopsFile = ../grunt-secrets.yaml;

  systemd.services.home-address-checkin = {
    description = "Tell the VPS the current home internet address";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${checkin}/bin/home-address-checkin";
      DynamicUser = true;
      StateDirectory = "home-address-checkin";
      LoadCredential = [
        "key:${secrets.home_address_checkin_key.path}"
        "known_hosts:${secrets.home_address_checkin_known_hosts.path}"
        "ntfy_token:${secrets.ntfy_token.path}"
        "ntfy_url:${secrets.ntfy_url.path}"
      ];
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
    };
  };

  systemd.timers.home-address-checkin = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*:0/10";
      RandomizedDelaySec = 60;
    };
  };
}
