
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
    services = [ ];
  };

  services.pia-vpn = {
    enable = true;
    region = "nl_amsterdam";
    certificateFile = ./modules/vpn/providers/ca.rsa.4096.crt;
    environmentFile = config.sops.templates."pia-credentials.env".path;
  };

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
  ];
}
