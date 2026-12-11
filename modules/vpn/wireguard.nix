{ config, lib, pkgs, ... }:

let
  cfg = config.services.vpnWireguard;

  start = pkgs.writeShellScript "vpn-wireguard-start" ''
    set -euo pipefail

    NS="${cfg.namespace}"
    IF="${cfg.interface}"
    CONFIG="${cfg.configFile}"
    KEY="${cfg.privateKeyFile}"

    test -s "$CONFIG"
    test -s "$KEY"

    address="$(jq -er '.address' "$CONFIG")"
    endpoint="$(jq -er '.endpointAddress' "$CONFIG")"
    port="$(jq -er '.endpointPort' "$CONFIG")"
    public_key="$(jq -er '.peerPublicKey' "$CONFIG")"
    allowed_ips="$(jq -er '.allowedIPs | join(", ")' "$CONFIG")"

    private_key="$(cat "$KEY")"

    # Remove stale interfaces from previous runs.
    ip -n "$NS" link del "$IF" 2>/dev/null || true
    ip link del "$IF" 2>/dev/null || true

    # Create WireGuard in the host namespace first so its outer UDP socket
    # binds to the host's routing table, then move it into the VPN namespace.
    ip link add "$IF" type wireguard
    ip link set "$IF" netns "$NS"

    ip -n "$NS" address add "$address" dev "$IF"

    ip netns exec "$NS" wg setconf "$IF" /dev/stdin <<EOF
    [Interface]
    PrivateKey = $private_key

    [Peer]
    PublicKey = $public_key
    AllowedIPs = $allowed_ips
    Endpoint = $endpoint:$port
    PersistentKeepalive = 25
    EOF

    ip -n "$NS" route replace default dev "$IF"
    ip -n "$NS" link set "$IF" up

    # Write namespace resolv.conf (module dnsServers overrides provider config).
    mkdir -p "/etc/netns/$NS"
    dns_conf="$(jq -r --argjson override '${builtins.toJSON cfg.dnsServers}' '
      (if ($override | length) > 0 then $override else (.dnsServers // []) end)
      | map("nameserver " + .)
      | join("\n")
    ' "$CONFIG")"

    if [ -n "$dns_conf" ]; then
      printf '%s\n' "$dns_conf" > "/etc/netns/$NS/resolv.conf"
      chmod 644 "/etc/netns/$NS/resolv.conf"
    else
      rm -f "/etc/netns/$NS/resolv.conf"
    fi

    echo "WireGuard interface $IF established in namespace $NS"
  '';

  stop = pkgs.writeShellScript "vpn-wireguard-stop" ''
    ip -n "${cfg.namespace}" link del "${cfg.interface}" 2>/dev/null || true
    rm -f "/etc/netns/${cfg.namespace}/resolv.conf"
  '';

in
{
  options.services.vpnWireguard = {
    enable = lib.mkEnableOption "generic WireGuard VPN namespace interface";

    namespace = lib.mkOption {
      type = lib.types.str;
      default = "vpn";
      description = "Target network namespace for the WireGuard interface.";
    };

    interface = lib.mkOption {
      type = lib.types.str;
      default = "wg-vpn";
      description = "Name of the WireGuard interface.";
    };

    configFile = lib.mkOption {
      type = lib.types.path;
      default = "/run/vpn/wireguard.json";
      description = "Runtime JSON configuration supplied by a VPN provider.";
    };

    privateKeyFile = lib.mkOption {
      type = lib.types.path;
      default = "/run/vpn/private-key";
      description = "Path to the runtime WireGuard private key.";
    };

    dnsServers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "Custom DNS servers to use inside the namespace. Overrides provider DNS when non-empty.";
    };

    after = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "vpn-namespace.service" ];
    };

    requires = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "vpn-namespace.service" ];
    };
  };

  config = lib.mkIf cfg.enable {
    boot.kernelModules = [ "wireguard" ];

    systemd.services.vpn-wireguard = {
      description = "Generic WireGuard VPN interface";
      wantedBy = [ "multi-user.target" ];

      after = cfg.after;
      requires = cfg.requires;
      bindsTo = cfg.requires;

      path = with pkgs; [ coreutils iproute2 jq wireguard-tools ];

      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = start;
        ExecStop = stop;
        User = "root";
      };
    };
  };
}