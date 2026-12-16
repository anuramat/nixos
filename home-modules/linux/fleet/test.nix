# a VM test of the fleet core's Nix side: the hub's module
# (nixos-configurations/anuramat-root/fleet) on anuramat-root, and this
# module, with the fleet monitor's, on two hosts, a and b; built on demand:
# `nix build .#fleet-test`; each host generates its key at boot, and the
# test hands the public ones to the hub, which it starts then
{ inputs, pkgs }:
let
  inherit (pkgs) lib;
  user = inputs.self.consts.user.username;
  home = "/home/${user}";
  # the fleet of the test, for the modules
  testInputs = inputs // {
    self = inputs.self // {
      hosts = lib.genAttrs [
        "a"
        "b"
        inputs.self.consts.fleet.host
      ] (_: { });
    };
  };
  monitor = ../../heavy-linux/desktop/noctalia/fleet-monitor;
  daemonHost =
    name:
    { config, ... }:
    {
      imports = [ inputs.home-manager.nixosModules.home-manager ];
      # logind asks it whether the daemon may delay a suspend
      security.polkit.enable = true;
      users.users.${user} = {
        isNormalUser = true;
        linger = true;
      };
      systemd.services.fleet-test-key = {
        wantedBy = [ "multi-user.target" ];
        before = [ "user@1000.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [ pkgs.openssh ];
        script = ''
          install -d -o ${user} -m 700 ${home}/.ssh
          ssh-keygen -q -t ed25519 -N "" -C ${name} -f ${home}/.ssh/id_ed25519
          chown ${user} ${home}/.ssh/id_ed25519*
        '';
      };
      home-manager = {
        useGlobalPkgs = true;
        extraSpecialArgs.inputs = testInputs;
        users.${user} =
          { lib, ... }:
          {
            imports = [
              ./.
              monitor
            ];
            # what the rest of the layers would declare and set
            options.programs.noctalia.settings = lib.mkOption { type = lib.types.anything; };
            config = {
              home.stateVersion = config.system.stateVersion;
              lib.shellcheck.excludeShellChecks = [ ];
              lib.agents.sessions.jq = ../../heavy-linux/agents/sessions;
              programs.zellij.enable = true;
              fleet = {
                publishers.test = {
                  command = "echo '{\"n\": 1}'";
                  interval = 5;
                };
                handlers.echo = ''cat >/tmp/echo-"$FLEET_FROM"'';
                handlers.fail = "exit 1";
              };
            };
          };
      };
    };
in
pkgs.testers.runNixOSTest {
  name = "fleet";
  node.specialArgs.inputs = testInputs;
  nodes = {
    ${inputs.self.consts.fleet.host} = {
      imports = [ ../../../nixos-configurations/anuramat-root/fleet ];
      # it's opened on the tailnet's interface only
      networking.firewall.allowedTCPPorts = [ inputs.self.consts.fleet.port ];
      users.users.${user}.isNormalUser = true;
      # the keys of the test's hosts, once they've made them
      systemd.services.fleet-hub = {
        wantedBy = lib.mkForce [ ];
        serviceConfig.ExecStart = lib.mkForce "${lib.getExe pkgs.fleet} hub --listen [::]:${toString inputs.self.consts.fleet.port} --keys /etc/fleet-keys.json";
      };
    };
    a = daemonHost "a";
    b = daemonHost "b";
  };
  testScript = ''
    import json

    hub = ${builtins.replaceStrings [ "-" ] [ "_" ] inputs.self.consts.fleet.host}

    def fleet(m, args, stdin=None):
        cmd = "fleet " + args
        if stdin is not None:
            cmd = f"echo {json.dumps(json.dumps(stdin))} | {cmd}"
        return m.execute(f"su ${user} -c {json.dumps('export XDG_RUNTIME_DIR=/run/user/1000; ' + cmd)}")

    def user_unit(m, action, unit):
        m.succeed(f"su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 systemctl --user {action} {unit}'")

    start_all()
    keys = {}
    for name, m in [("a", a), ("b", b)]:
        m.wait_for_unit("fleet-test-key.service")
        keys[name] = [m.succeed("cat ${home}/.ssh/id_ed25519.pub").strip()]
    hub.succeed(f"echo {json.dumps(json.dumps(keys))} >/etc/fleet-keys.json && systemctl start fleet-hub")
    for m in [a, b]:
        m.wait_for_unit("user@1000.service")
        m.wait_until_succeeds("su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 fleet status' | grep -q '\"connected\":true'", timeout=60)

    with subtest("publishers reach the other host"):
        b.wait_until_succeeds("su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 fleet get a/test' | grep -q '\"n\":1'", timeout=30)
        rc, out = fleet(b, "get 'a/*'")
        state = json.loads(out)
        for key in ["a/test", "a/hardware", "a/jobs", "a/zellij", "fleet/online"]:
            assert key in state, (key, state)
        assert set(state["fleet/online"]["value"]) == {"a", "b"}, state

    with subtest("messages are delivered, or refused"):
        rc, _ = fleet(a, "send b echo", {"x": 1})
        assert rc == 0, rc
        b.succeed("grep -q '\"x\"' /tmp/echo-a")
        rc, _ = fleet(a, "send b fail", {})
        assert rc == 2, rc
        rc, _ = fleet(a, "send b nohandler", {})
        assert rc == 2, rc

    with subtest("a message to an offline host is queued, and delivered when it's back"):
        user_unit(b, "stop", "fleet")
        a.wait_until_succeeds("! su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 fleet get fleet/online' | grep -q '\"b\":{'", timeout=10)
        rc, _ = fleet(a, "send -t 2 b echo", {"queued": True})
        assert rc == 1, rc
        user_unit(b, "start", "fleet")
        b.wait_until_succeeds("grep -q queued /tmp/echo-a", timeout=30)

    with subtest("a host that suspends is offline at once"):
        b.succeed("systemd-inhibit --list --no-pager | grep -q fleet")
        fleet(b, "pretend-sleep")
        a.wait_until_succeeds("! su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 fleet get fleet/online' | grep -q '\"b\":{'", timeout=3)
        fleet(b, "pretend-sleep --end")
        a.wait_until_succeeds("su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 fleet get fleet/online' | grep -q '\"b\":{'", timeout=30)

    with subtest("the active host follows presence"):
        rc, out = fleet(b, "active")
        assert out.strip() == "", out
        fleet(a, "set --now presence", {"state": "active", "locked": False, "since": 1})
        b.wait_until_succeeds("su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 fleet active' | grep -qx a", timeout=10)
        fleet(b, "set --now presence", {"state": "active", "locked": False, "since": 2})
        a.wait_until_succeeds("su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 fleet active' | grep -qx b", timeout=10)
        fleet(b, "set --now presence", {"state": "active", "locked": True, "since": 2})
        a.wait_until_succeeds("su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 fleet active' | grep -qx a", timeout=10)

    with subtest("presence survives a restart of the daemon"):
        user_unit(a, "restart", "fleet")
        a.wait_until_succeeds("su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 fleet get a/presence' | grep -q locked", timeout=30)

    with subtest("the monitor renders the replica"):
        rc, out = a.execute("su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 fleet-monitor --json'")
        assert rc == 0, out
        sections = {s["name"]: s for s in json.loads(out)}
        assert set(sections) == {"a", "b", "${inputs.self.consts.fleet.host}", "uc3", "tokens"}, sections
        assert sections["a"]["offline"] is False, sections["a"]
        assert {"text": "active", "style": "primary"} in sections["a"]["cells"], sections["a"]
        assert sections["${inputs.self.consts.fleet.host}"]["offline"] is True, sections
  '';
}
