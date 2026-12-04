# TODO tidy comments
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  inherit (inputs.self.consts.user) username;
in
{
  imports = [
    ./containers.nix
    ./peripherals.nix
    ./qrcp.nix
    ./rice.nix
  ];

  hardware = {
    enableAllFirmware = true; # as in "regardless of license"; implies redistributable
    enableAllHardware = true;
  };

  virtualisation = {
    waydroid = {
      enable = true;
      package = pkgs.waydroid-nftables;
    };
  };

  users.users.${username}.extraGroups = [
    "video" # screen brightness
    "audio" # just in case (?)
    "camera" # gphoto2
    "scanner"
    "lp" # printers
    "wireshark" # packet capture
  ];

  services.getty = lib.mkIf (config.boot.initrd.luks.devices != { }) {
    autologinUser = username;
    autologinOnce = true;
  };

  security = {
    soteria.enable = true; # polkit auth agent
    rtkit.enable = true; # realtime kit, hands out realtime priority to user processes
    pam.services.login.gnupg = {
      # NOTE noctalia lockscreen also triggers this
      enable = true;
      noAutostart = true;
    };
  };

  home-manager = {
    users.${username} = {
      imports = with inputs.self.homeModules; [
        local
        local-linux
        heavy
        heavy-linux
      ];
    };
  };

  programs = {
    corefreq = {
      enable = true;
      # nixpkgs installs the module without the kernel's module flags, which leaves it
      # without the certificate that aggregateModules needs
      package = config.boot.kernelPackages.corefreq.overrideAttrs (old: {
        installFlags = old.installFlags ++ config.boot.kernelPackages.kernelModuleMakeFlags;
      });
    };
    gpu-screen-recorder.enable = true; # NOTE doesn't install the package
    steam.enable = true;
    captive-browser.enable = true;
    gphoto2.enable = true; # camera interface
    obs-studio.enableVirtualCamera = true; # set up the v4l2loopback kernel module, used in home-manager
    gnome-disks.enable = true; # udisks2 frontend
    wireshark.enable = true; # tshark, with a dumpcap wrapper that can capture
    appimage = {
      enable = true;
      binfmt = true;
    };
    nix-ld = {
      enable = true;
      libraries = with pkgs; [
        icu
        gmp
        glibc
      ];
    };
  };

  environment.etc."udisks2/mount_options.conf" = {
    text = ''
      [defaults]
      btrfs_defaults=compress=zstd
    '';
  };

  services = {
    logind.settings.Login = {
      HandlePowerKey = "suspend";
      HandleSuspendKey = "suspend";
      HandleHibernateKey = "suspend";
    };
    fwupd.enable = true; # LVFS firmware updates
    udisks2 = {
      enable = true;
      mountOnMedia = true;
    };
    pipewire = {
      enable = true;
      alsa = {
        enable = true;
      };
      pulse.enable = true;
    };
    # Enable CUPS to print documents, available @ http://localhost:631/
    printing = {
      enable = true;
      drivers = [ ]; # some printers need additional drivers
    };
    # Implementation for Multicast DNS aka Zeroconf aka Apple Rendezvous aka Apple Bonjour
    # which is responsible for network printers autodiscovery (not only that)
    avahi = {
      enable = true;
      nssmdns4 = true;
      openFirewall = true; # Open udp 5353 for network devices discovery
    };
  };
  hardware = {
    graphics.enable = true;
    printers = { }; # some printers need additional configuration
    sane = {
      enable = true;
      extraBackends = [ ];
    };
    bluetooth = {
      enable = true;
      powerOnBoot = false;
    };
  };

  # TODO move to local-minimal; the rest to local-heavy
  boot.loader = {
    # on desktops we expect efi
    systemd-boot = {
      enable = true;
      configurationLimit = 10;
      memtest86.enable = true;
      edk2-uefi-shell.enable = true;
      netbootxyz.enable = true;
    };
    efi.canTouchEfiVariables = true;
  };

  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
    # development, jupyter, etc
    8000
    8080
    8888
  ];
}
