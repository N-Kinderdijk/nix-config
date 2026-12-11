{ config, lib, pkgs, ... }:

let
  cfg = config.services.pia-vpn;

  script = pkgs.writeShellScript "pia-provision" ''
    set -euo pipefail

    RUNTIME="/run/vpn"
    serverlist="https://serverlist.piaservers.net/vpninfo/servers/v4"

    echo "Fetching PIA server list..."
    allregions="$(curl --fail --silent --show-error --max-time 10 "$serverlist" | head -n 1)"

    region="$(jq -c --arg id "${cfg.region}" '.regions[] | select(.id == $id)' <<< "$allregions")"
    if [ -z "$region" ]; then
      echo "Region not found: ${cfg.region}" >&2
      exit 1
    fi

    meta_ip="$(jq -r '.servers.meta[0].ip' <<< "$region")"
    meta_hostname="$(jq -r '.servers.meta[0].cn' <<< "$region")"
    wg_ip="$(jq -r '.servers.wg[0].ip' <<< "$region")"
    wg_hostname="$(jq -r '.servers.wg[0].cn' <<< "$region")"

    echo "Selected PIA region: ${cfg.region} ($wg_hostname)"

    echo "Generating authentication token..."
    token_response="$(curl \
      --fail --silent --show-error --max-time 10 \
      -u "$PIA_USER:$PIA_PASS" \
      --connect-to "$meta_hostname::$meta_ip" \
      --cacert "${cfg.certificateFile}" \
      "https://$meta_hostname/authv3/generateToken")"

    token="$(jq -er 'select(.status == "OK") | .token' <<< "$token_response")"

    echo "Generating WireGuard credentials..."
    private_key="$(wg genkey)"
    public_key="$(printf '%s' "$private_key" | wg pubkey)"

    response="$(curl \
      --fail --silent --show-error --max-time 10 \
      --get \
      --connect-to "$wg_hostname:1337:$wg_ip:1337" \
      --cacert "${cfg.certificateFile}" \
      --data-urlencode "pt=$token" \
      --data-urlencode "pubkey=$public_key" \
      "https://$wg_hostname:1337/addKey")"

    jq -e '.status == "OK"' <<< "$response" >/dev/null

    address="$(jq -er '.peer_ip' <<< "$response")"
    peer_key="$(jq -er '.server_key' <<< "$response")"
    port="$(jq -er '.server_port | numbers' <<< "$response")"
    dns_servers="$(jq -c '.dns_servers // ["10.0.0.243"]' <<< "$response")"

    echo "Writing WireGuard runtime configuration..."
    umask 077

    printf '%s\n' "$private_key" > "$RUNTIME/private-key"

    jq -n \
      --arg address "$address/32" \
      --arg endpointAddress "$wg_ip" \
      --arg peerPublicKey "$peer_key" \
      --argjson endpointPort "$port" \
      --argjson dnsServers "$dns_servers" \
      '{
        address: $address,
        endpointAddress: $endpointAddress,
        endpointPort: $endpointPort,
        peerPublicKey: $peerPublicKey,
        dnsServers: $dnsServers,
        allowedIPs: ["0.0.0.0/0"]
      }' > "$RUNTIME/wireguard.json"

    echo "PIA credentials provisioned successfully."
  '';

in
{
  options.services.pia-vpn = {
    enable = lib.mkEnableOption "PIA WireGuard provisioning";

    region = lib.mkOption {
      type = lib.types.str;
      default = "nl_amsterdam";
      description = "PIA region ID.";
    };

  certificateFile = lib.mkOption {
    type = lib.types.path;
    default = pkgs.fetchurl {
      url = "https://raw.githubusercontent.com/pia-foss/manual-connections/master/ca.rsa.4096.crt";
      hash = "sha256-Mumx0UM+qXYU8qFMbjWOP1fAVwzJ9rLugSaZumlsZqs=";
    };
    description = "Path to PIA's ca.rsa.4096.crt certificate.";
  };

    environmentFile = lib.mkOption {
      type = lib.types.str;
      description = "Environment file containing PIA_USER and PIA_PASS.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.pia-vpn = {
      description = "Provision PIA WireGuard credentials";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];

      path = with pkgs; [ coreutils curl jq wireguard-tools ];

      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        EnvironmentFile = cfg.environmentFile;
        RuntimeDirectory = "vpn";
        RuntimeDirectoryMode = "0700";
        RuntimeDirectoryPreserve = "yes";
        ExecStart = script;
        TimeoutStartSec = "90s";
      };
    };

    systemd.services.vpn-wireguard = {
      requires = [ "pia-vpn.service" ];
      bindsTo = [ "pia-vpn.service" ];
      after = [ "pia-vpn.service" ];
    };

    services.vpnWireguard = {
      enable = true;
      configFile = "/run/vpn/wireguard.json";
      privateKeyFile = "/run/vpn/private-key";
    };
  };
}