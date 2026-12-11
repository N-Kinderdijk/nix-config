{ config, lib, pkgs, ... }:

let
  cfg = config.services.vpnWireguard;
  overrideDnsJson = builtins.toJSON cfg.dnsServers;

  startScript = pkgs.writeShellScript "vpn-wireguard-start" ''
    set -euo pipefail

    NS="${cfg.namespace}"
    IFACE="${cfg.interfaceName}"

    address="$(jq -er '.address' "${cfg.configFile}")"
    endpoint_addr="$(jq -er '.endpointAddress' "${cfg.configFile}")"
    endpoint_port="$(jq -er '.endpointPort' "${cfg.configFile}")"
    peer_key="$(jq -er '.peerPublicKey' "${cfg.configFile}")"
    allowed_ips="$(jq -r '.allowedIPs | join(",")' "${cfg.configFile}")"

    # Remove any stale interface from a prior failed run
    ip link del "$IFACE" 2>/dev/null || true
    ip -n "$NS" link del "$IFACE" 2>/dev/null || true

    # Create and configure WireGuard in the root namespace first so its
    # UDP socket binds to the host's physical uplink
    ip link add dev "$IFACE" type wireguard
    wg set "$IFACE" \
      private-key "${cfg.privateKeyFile}" \
      peer "$peer_key" \
      endpoint "$endpoint_addr:$endpoint_port" \
      allowed-ips "$allowed_ips" \
      persistent-keepalive 25

    # Move interface into the isolated namespace (resets link state to DOWN)
    ip link set "$IFACE" netns "$NS"

    # Assign address, bring link UP first, then add default route
    ip -n "$NS" addr add "$address" dev "$IFACE"
    ip -n "$NS" link set "$IFACE" up
    ip -n "$NS" route add default dev "$IFACE"

    # Configure namespace-scoped DNS (/etc/netns/<ns>/resolv.conf)
    mkdir -p "/etc/netns/$NS"
    if [ '${overrideDnsJson}' != "[]" ]; then
      jq -r '.[] | "nameserver " + .' <<< '${overrideDnsJson}' > "/etc/netns/$NS/resolv.conf"
    else
      jq -r '.dnsServers[] | "nameserver " + .' "${cfg.configFile}" > "/etc/netns/$NS/resolv.conf"
    fi
  '';

  stopScript = pkgs.writeShellScript "vpn-wireguard-stop" ''
    set -euo pipefail
    ip -n "${cfg.namespace}" link del "${cfg.interfaceName}" 2>/dev/null || true
    ip link del "${cfg.interfaceName}" 2>/dev/null || true
  '';

in
{
  options.services.vpnWireguard = {
    enable = lib.mkEnableOption "Generic WireGuard VPN inside network namespace";

    namespace = lib.mkOption {
      type = lib.types.str;
      default = "vpn";
      description = "Target network namespace name.";
    };

    interfaceName = lib.mkOption {
      type = lib.types.str;
      default = "wg-vpn";
      description = "WireGuard network interface name inside the namespace.";
    };

    configFile = lib.mkOption {
      type = lib.types.str;
      default = "/run/vpn/wireguard.json";
      description = "Path to runtime WireGuard JSON configuration.";
    };

    privateKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/run/vpn/private-key";
      description = "Path to WireGuard private key file.";
    };

    dnsServers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Optional DNS override list; uses provider DNS from configFile if empty.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.vpn-wireguard = {
      description = "Generic WireGuard VPN interface";
      wantedBy = [ "multi-user.target" ];
      requires = [ "vpn-namespace.service" ];
      after = [ "vpn-namespace.service" ];

      path = with pkgs; [ coreutils iproute2 jq wireguard-tools ];

      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = startScript;
        ExecStop = stopScript;
      };
    };
  };
}