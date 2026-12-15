# windows 11 VM with the passed-through 4070, installed unattended by
# `win11-install`; only the Windows ISO is provided by hand, see iso
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  img = "/var/lib/libvirt/images/win11.qcow2";

  fetchzip =
    url: hash:
    pkgs.fetchzip {
      inherit url hash;
      extension = "zip"; # the looking glass URL doesn't end in .zip
      stripRoot = false;
    };
  # the Windows 11 (multi-edition, English, x64) ISO from
  # https://www.microsoft.com/software-download/windows11; not in the store,
  # so that the system builds on hosts without it, and only used by the install
  iso = "/var/lib/libvirt/images/win11.iso";
  isoHash = "bd4307df32bc8af33b39ccecb1174aeb345386630f89a2b86c7a4e36b55ea650";

  # looking glass host version installed in the guest, which the client must
  # match; like stateVersion, it's bumped by hand: install the new host in the
  # guest (https://looking-glass.io/artifact/VERSION/host), then update this
  # and the hash below
  lgVersion = "B7";
  lgClient =
    config.home-manager.users.${inputs.self.consts.user.username}.programs.looking-glass-client.package;
  lgHost = fetchzip "https://looking-glass.io/artifact/${lgVersion}/host" "sha256-u6HTpiWrfY0u4y39YFzL/Ok/pvY++tixfRo92a4zJZw=";
  nvidia = pkgs.fetchurl {
    url = "https://us.download.nvidia.com/Windows/621.14/621.14-notebook-win10-win11-64bit-international-dch-whql.exe";
    hash = "sha256-mGewyGiZcsQZiFk1uzhtmZr/+jOv1RTK2zhO6E7809M=";
  };
  # for the guest tools' virtiofs service, which mounts the host's shared folder
  winfsp = pkgs.fetchurl {
    url = "https://github.com/winfsp/winfsp/releases/download/v2.1/winfsp-2.1.25156.msi";
    hash = "sha256-Bzpw4A93Qj40vtmLhuYA3vkzk7pYIiBPrFeikyTbn3o=";
  };
  # virtual display driver; despite the name, the driver is amd64
  vdd = fetchzip "https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/download/25.7.23/VirtualDisplayDriver-x86.Driver.Only.zip" "sha256-TTEeagtnEAoUiFZqFog183NAGIOe8kCmTm1p5wVIfa0=";
  # creates the root device that the virtual display driver binds to
  nefcon = fetchzip "https://github.com/nefarius/nefcon/releases/download/v1.21.1/nefcon_v1.21.1.zip" "sha256-xh/aeN+TkqfQAK6ASH7QpbTn4CAUnKA48QZCJ8LJd8U=";

  unattend =
    pkgs.runCommandLocal "win11-unattend.iso"
      {
        nativeBuildInputs = [
          pkgs.xorriso
          pkgs.perl
        ];
      }
      ''
        mkdir -p d/vdd
        cp ${./autounattend.xml} d/autounattend.xml
        cp ${./setup.ps1} d/setup.ps1
        cp ${lgHost}/looking-glass-host-setup.exe ${nefcon}/x64/nefconc.exe d/
        cp ${nvidia} d/nvidia.exe
        cp ${winfsp} d/winfsp.msi
        cp ${vdd}/VirtualDisplayDriver/{MttVDD.inf,MttVDD.dll,mttvdd.cat} d/vdd/
        # the panel's 3200x2000@165 as the only mode, so that windows uses it;
        # the global refresh rates apply to every resolution
        perl -0pe 's|<global>.*</global>|<global><g_refresh_rate>165</g_refresh_rate></global>|s;
          s|<resolutions>.*</resolutions>|<resolutions><resolution><width>3200</width><height>2000</height><refresh_rate>165</refresh_rate></resolution></resolutions>|s' \
          ${vdd}/VirtualDisplayDriver/vdd_settings.xml > d/vdd/vdd_settings.xml
        xorriso -as mkisofs -J -r -V UNATTEND -o $out d
      '';

  installing = {
    # vga only for the install: looking glass needs the 4070 to be the only display
    video = ''
      <model type="vga"/>
      <!-- off 00:01, which would shift the root ports, so that the 4070 would
           come back without its driver as a new device once vga is gone -->
      <address type="pci" domain="0x0000" bus="0x00" slot="0x10" function="0x0"/>
    '';
    # install media
    media = ''
      <disk type="file" device="cdrom">
        <driver name="qemu" type="raw"/>
        <source file="${iso}"/>
        <target dev="sda" bus="sata"/>
        <readonly/>
        <boot order="2"/>
      </disk>
    '';
  };
  installed = {
    video = ''<model type="none"/>'';
    media = "";
  };
  domain =
    vars:
    pkgs.replaceVars ./domain.xml (
      vars
      // {
        inherit unattend;
        inherit (config.users.users.${inputs.self.consts.user.username}) home;
        virtio = pkgs.virtio-win.src;
      }
    );

  path = with config.virtualisation.libvirtd; [
    package
    qemu.package
  ];

  # run by the win11-install command
  install = pkgs.writeShellApplication {
    name = "win11-install-unit";
    runtimeInputs = path ++ [ pkgs.coreutils ];
    text = ''
      # take the dGPU before anything is replaced, which fails if the host
      # is using it; once the VM runs, the host has no driver for it
      ${config.virtualisation.libvirtd.hooks.qemu.win11-gpu} win11 prepare

      # drop the previous install's UEFI variables and TPM state, if any
      virsh undefine --nvram --tpm win11 || true
      qemu-img create -f qcow2 ${img} 512G
      virsh define ${domain installing}

      # windows asks to press a key to boot from the ISO; until setup
      # starts writing the disk, reboot and press Enter through the prompt
      for _ in 1 2 3 4 5; do
        virsh start win11 || virsh reset win11
        for _ in $(seq 30); do sleep 0.5; virsh send-key win11 KEY_ENTER >/dev/null; done
        sleep 120
        [ "$(du -k ${img} | cut -f1)" -gt 100000 ] && break
      done

      # setup.ps1 shuts the guest down when it's done
      until [ "$(virsh domstate win11)" = "shut off" ]; do sleep 10; done
      virsh define ${domain installed}
      virsh start win11
    '';
  };
in
{
  assertions = [
    {
      assertion = lgClient.version == lgVersion;
      message = "looking-glass-client is ${lgClient.version}, but the win11 guest's host is ${lgVersion}; see lgVersion in nixos-configurations/anuramat-ll7/win11/default.nix";
    }
  ];

  environment.systemPackages = [
    # click-to-capture latency benchmark, see ./latency.py
    (pkgs.writers.writePython3Bin "win11-latency" {
      libraries = with pkgs.python3Packages; [
        evdev
        # with bindings for wlr-screencopy, which it doesn't ship
        (pywayland.overridePythonAttrs (_: {
          postPatch = ''
            substituteInPlace pywayland/scanner/__main__.py --replace-fail \
              'default=[xml_file],' \
              'default=[xml_file, "${pkgs.wlr-protocols}/share/wlr-protocols/unstable/wlr-screencopy-unstable-v1.xml"],'
          '';
        }))
      ];
      flakeIgnore = [ "E501" ];
    } ./latency.py)
    # (re)installs the VM, in a transient unit, so that it outlives the
    # terminal; follow it with `journalctl -fu win11-install`
    (pkgs.writeShellApplication {
      name = "win11-install";
      text = ''
        sha256sum -c <<< "${isoHash}  ${iso}"
        if [ -e ${img} ]; then
          read -rp "replace the installed VM? [y/N] " answer
          [ "$answer" = y ]
        fi
        exec systemd-run --unit win11-install --collect -p RuntimeMaxSec=3h ${lib.getExe install}
      '';
    })
  ];

  home-manager.users.${inputs.self.consts.user.username}.navi.cheats.tools = ''
    # (re)install the windows VM, and follow the installation
    win11-install && journalctl -fu win11-install
  '';

  # (re)define the VM from the repo, if it's installed
  systemd.services.win11-define = {
    requires = [ "libvirtd.service" ];
    after = [ "libvirtd.service" ];
    wantedBy = [ "multi-user.target" ];
    inherit path;
    unitConfig.ConditionPathExists = img;
    serviceConfig.Type = "oneshot";
    script = "virsh define ${domain installed}";
  };
}
