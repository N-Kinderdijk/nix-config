{ config, lib, pkgs, ... }:

let
  cfg = config.services.vpnNamespace;

  namespace = cfg.name;
  interface = cfg.interface;

  serviceUnits = map
    (name:
      if lib.hasSuffix ".service" name
      then name
      else "${name}.service")
    cfg.services;

  createNamespace = pkgs.writeShellScript "vpn-namespace-start" ''
    set -euo pipefail

    mkdir -p /etc/netns/${namespace}
    ip netns del ${namespace} 2>/dev/null || true
    ip netns add ${namespace}
    ip -n ${namespace} link set lo up

    ${lib.optionalString cfg.hostDns.enable ''
      ip link del veth-${namespace}-h 2>/dev/null || true
      ip link add veth-${namespace}-h type veth peer name veth-${namespace}-n
      ip link set veth-${namespace}-n netns ${namespace}

      ip addr add ${cfg.hostDns.hostAddress}/30 dev veth-${namespace}-h
      ip link set veth-${namespace}-h up

      ip -n ${namespace} addr add ${cfg.hostDns.namespaceAddress}/30 dev veth-${namespace}-n
      ip -n ${namespace} link set veth-${namespace}-n up
    ''}

    ${lib.optionalString cfg.killSwitch ''
      ip netns exec ${namespace} nft -f - <<'EOF'
      table inet vpn {
        chain input {
          type filter hook input priority 0;
          policy drop;

          iifname "lo" accept
          ct state established,related accept
        }

        chain output {
          type filter hook output priority 0;
          policy drop;

          oifname "lo" accept
          oifname "${interface}" accept
          ${lib.optionalString cfg.hostDns.enable ''
            oifname "veth-${namespace}-n" ip daddr ${cfg.hostDns.hostAddress} udp dport 53 accept
            oifname "veth-${namespace}-n" ip daddr ${cfg.hostDns.hostAddress} tcp dport 53 accept
          ''}
        }

        chain forward {
          type filter hook forward priority 0;
          policy drop;
        }
      }
      EOF
    ''}
  '';

  removeNamespace = pkgs.writeShellScript "vpn-namespace-stop" ''
    ${lib.optionalString cfg.hostDns.enable ''
      ip link del veth-${namespace}-h 2>/dev/null || true
    ''}
    ip netns del ${namespace} 2>/dev/null || true
    rm -rf /etc/netns/${namespace}
  '';

in
{
  options.services.vpnNamespace = {
    enable = lib.mkEnableOption "isolated VPN network namespace";

    name = lib.mkOption {
      type = lib.types.str;
      default = "vpn";
      description = "Name of the Linux network namespace.";
    };

    interface = lib.mkOption {
      type = lib.types.str;
      default = "wg-vpn";
      description = "WireGuard interface permitted by the killswitch.";
    };

    killSwitch = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Drop all non-tunnel traffic inside the namespace using nftables.";
    };

    hostDns = {
      enable = lib.mkEnableOption "point-to-point veth bridge to reach a DNS resolver on the host";

      hostAddress = lib.mkOption {
        type = lib.types.str;
        default = "10.200.200.1";
        description = "Host-side IPv4 address for the veth DNS bridge.";
      };

      namespaceAddress = lib.mkOption {
        type = lib.types.str;
        default = "10.200.200.2";
        description = "Namespace-side IPv4 address for the veth DNS bridge.";
      };
    };

    services = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "Systemd services to run inside the VPN namespace.";
    };
  };

  config = lib.mkIf cfg.enable {
    boot.kernelModules = [ "wireguard" ];

    environment.systemPackages = with pkgs; [
      iproute2
      wireguard-tools
      nftables
    ];

    systemd.services = lib.mkMerge [
      {
        vpn-namespace = {
          description = "VPN network namespace";
          wantedBy = [ "multi-user.target" ];

          path = with pkgs; [ coreutils iproute2 nftables ];

          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = createNamespace;
            ExecStop = removeNamespace;
          };
        };
      }
      (lib.genAttrs serviceUnits (_: {
        requires = [
          "vpn-namespace.service"
          "vpn-wireguard.service"
        ];

        bindsTo = [
          "vpn-namespace.service"
          "vpn-wireguard.service"
        ];

        after = [
          "vpn-namespace.service"
          "vpn-wireguard.service"
        ];

        serviceConfig = {
          NetworkNamespacePath = "/run/netns/${namespace}";
          BindReadOnlyPaths = [
            "-/etc/netns/${namespace}/resolv.conf:/etc/resolv.conf"
          ];
        };
      }))
    ];
  };
}