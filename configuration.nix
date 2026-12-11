
{ config, lib, pkgs, ... }:

{
  imports = [
    ./modules/vpn
    ./hardware-configuration.nix
  ];


  sops = {
    defaultSopsFile = ./secrets/pia.yaml;
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

    secrets = {
      PIA_USER = { };
      PIA_PASS = { };

      THELOUNGE_USER = {
        sopsFile = ./secrets/thelounge.yaml;
        owner = "thelounge";
        mode = "0400";
        restartUnits = [ "thelounge.service" ];
      };

      THELOUNGE_PASSWORD = {
        sopsFile = ./secrets/thelounge.yaml;
        owner = "thelounge";
        mode = "0400";
        restartUnits = [ "thelounge.service" ];
      };
    };


    templates."pia-credentials.env" = {
      owner = "root";
      group = "root";
      mode = "0400";
      content = ''
        PIA_USER=${config.sops.placeholder.PIA_USER}
        PIA_PASS=${config.sops.placeholder.PIA_PASS}
      '';
    };
  };

  services.vpnNamespace = {
    enable = true;
    # Add systemd services here to lock their traffic to the VPN:
    services = [ "thelounge" ];
  };

  services.pia-vpn = {
    enable = true;
    region = "nl_amsterdam";
    environmentFile = config.sops.templates."pia-credentials.env".path;
  };

# 2. Run The Lounge on a Unix socket inside the namespace
  services.thelounge = {
    enable = true;
    public = false; # Private mode: keeps IRC sessions connected 24/7
    extraConfig = {
      host = "unix:/run/thelounge/thelounge.sock";
      reverseProxy = false;
      prefetch = true;
      theme = "Morning";
      prefetchStorage = true; # Fetches link previews through the VPN instead of your browser IP
      user=${config.sops.placeholder.THELOUNGE_USER}
      password=${config.sops.placeholder.THELOUNGE_PASSWORD}
    };
  };

  systemd.services.thelounge = {
    after = [ "vpn-wireguard.service" ];
    wants = [ "vpn-wireguard.service" ];
    serviceConfig = {
      RuntimeDirectory = "thelounge";
      RuntimeDirectoryMode = "0755";
      UMask = "0000";
    };
  };

  # 3. Bridge host TCP port 9000 -> /run/thelounge/thelounge.sock
  systemd.sockets.thelounge-proxy = {
    description = "TCP port 9000 socket for The Lounge";
    wantedBy = [ "sockets.target" ];
    listenStreams = [ "9000" ];
  };

  systemd.services.thelounge-proxy = {
    description = "Forward TCP port 9000 to The Lounge Unix socket";
    requires = [ "thelounge.service" "thelounge-proxy.socket" ];
    after = [ "thelounge.service" "thelounge-proxy.socket" ];
    serviceConfig = {
      ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd /run/thelounge/thelounge.sock";
    };
  };

  # 4. Open TCP port 9000 in the host firewall
  networking.firewall.allowedTCPPorts = [ 9000 ];

  systemd.services.pia-vpn.restartTriggers = [ ./secrets/pia.yaml ];

  # services.vpnWireguard.dnsServers = [ "9.9.9.9" "1.1.1.1" ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.hostName = "nixserver";
  networking.networkmanager.enable = true;

  time.timeZone = "Europe/Amsterdam";

  i18n.defaultLocale = "en_US.UTF-8";

  services.openssh.enable = true;

  users.users.nixos = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDrcYl6c0CQsAlLWCS9K5Rles0LqnpaNC2zNgkrjCNWI"
    ];
  };

  security.sudo.wheelNeedsPassword = false;

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  system.stateVersion = "26.11";

  environment.systemPackages = with pkgs; [
    git
    vim
    wget
    curl
    htop
    wireguard-tools
    iproute2
    jq
    thelounge
  ];
}
