# a VM test of the fleet core's Nix side: the hub's module
# (nixos-configurations/anuramat-root/fleet) on anuramat-root, and this
# module, with the fleet monitor's, on two hosts, a and b, and the one of its
# watchapp (nixos-configurations/anuramat-root/pebble) on a; built on demand:
# `nix build .#fleet-test`; both hosts sign with nixpkgs' snake-oil ed25519
# key
{ inputs, pkgs }:
let
  inherit (pkgs) lib;
  user = inputs.self.consts.user.username;
  snakeOil = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
  # the fleet of the test, for the modules
  testInputs = inputs // {
    self = inputs.self // {
      hosts = lib.genAttrs [
        "a"
        "b"
        inputs.self.consts.fleet.host
      ] (_: { });
      keys = lib.genAttrs [ "a" "b" ] (_: {
        clientKeys = [ snakeOil.snakeOilEd25519PublicKey ];
      });
    };
  };
  monitor = ../../heavy-linux/desktop/noctalia/fleet-monitor;
  daemonHost =
    { config, ... }:
    {
      imports = [ inputs.home-manager.nixosModules.home-manager ];
      # logind asks it whether the daemon may delay a suspend
      security.polkit.enable = true;
      users.users.${user} = {
        isNormalUser = true;
        # the agent user's name comes first
        uid = 1000;
        linger = true;
      };
      # whose jobs the jobs publisher announces; the hosts let the primary
      # user, a member of its group, read them
      users.users.${inputs.self.consts.agent.username} = {
        isNormalUser = true;
        homeMode = "0755";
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
              home.file.".ssh/id_ed25519".source = snakeOil.snakeOilEd25519PrivateKey;
              lib.shellcheck.excludeShellChecks = [ ];
              programs.zellij.enable = true;
              fleet = {
                publishers.test = {
                  command = "echo '{\"n\": 1}'";
                  interval = 5;
                };
                handlers = {
                  echo = ''cat >/tmp/echo-"$FLEET_FROM"'';
                  fail = "exit 1";
                  # a line each, in one write
                  "agent.message" = "${lib.getExe pkgs.jq} -c . >>/tmp/agent-message";
                  notification = "${lib.getExe pkgs.jq} -c . >>/tmp/notification";
                };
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
    };
    a.imports = [
      daemonHost
      ../../../nixos-configurations/anuramat-root/pebble
    ];
    # it suspends, which neither virtio-fs nor 9p supports, so it shares no
    # directory with the host, the store included; home-manager's activation
    # writes to the store
    b = {
      imports = [ daemonHost ];
      virtualisation = {
        useNixStoreImage = true;
        writableStore = true;
        sharedDirectories = lib.mkForce { };
      };
    };
  };
  testScript = ''
    import datetime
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
    hub.wait_for_unit("fleet-hub.service")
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

    with subtest("a job's end goes to its owner and watchers, and to the active host's desktop"):
        j = "${inputs.self.consts.agent.homeDir}/jobs/t"
        b.succeed(f"mkdir -p {j} && touch {j}/log && echo 'a test' >{j}/desc && echo a:p:1 >{j}/owner && echo a:p:2 >{j}/watchers")
        b.succeed(f"echo 'success exited 0' >{j}/result")
        a.wait_until_succeeds("grep -c job-finished /tmp/agent-message | grep -qx 2", timeout=30)
        messages = [json.loads(m) for m in a.succeed("cat /tmp/agent-message").splitlines()]
        assert sorted(m["id"] for m in messages) == ["1", "2"], messages
        assert {m["project"] for m in messages} == {"p"}, messages
        assert messages[0]["message"] == '<job-finished job="b:t" desc="a test">success exited 0</job-finished>', messages
        # a is the active host, see above
        a.wait_until_succeeds("test -s /tmp/notification", timeout=30)
        notification = json.loads(a.succeed("cat /tmp/notification"))
        assert notification == {"origin": "b", "title": "a test", "message": "b:t: success exited 0"}, notification

    with subtest("the monitor renders the replica"):
        rc, out = a.execute("su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 fleet-monitor --json'")
        assert rc == 0, out
        sections = {s["name"]: s for s in json.loads(out)}
        assert set(sections) == {"a", "b", "${inputs.self.consts.fleet.host}", "uc3", "tokens"}, sections
        assert sections["a"]["offline"] is False, sections["a"]
        assert sections["${inputs.self.consts.fleet.host}"]["offline"] is True, sections

    with subtest("the watchapp's rows are served"):
        session = {"pid": "1", "id": "1a2b", "name": "claude", "cwd": "/p", "project": "p", "pane": "s:1", "origin": None, "lock": "", "blocker": "Which one?"}
        # a spawned session isn't the user's business
        fleet(a, "set --now sessions", [session, session | {"pid": "2", "id": "3c4d", "pane": "s:2", "origin": "/p"}])
        out = a.succeed("curl -sS --fail http://localhost:7471/")
        rows = [row.split("\x1f") for row in out.split("\x1e")[:-1]]
        assert all(len(row) == 2 for row in rows), out
        headers = [text for text, _ in rows if text[0] == "#"]
        assert rows[:2] == [["#needs you: 1", ""], [" p 1a2b a", "Which one?"]], out
        assert [h.split()[0] for h in headers[1:]] == ["#a", "#b", "#tokens", "#${inputs.self.consts.fleet.host}", "#uc3"], out
        user_unit(a, "stop", "fleet")
        assert a.succeed("curl -sS -o /dev/null -w '%{http_code}' http://localhost:7471/") == "503"
        user_unit(a, "start", "fleet")

    # last: the guest hangs while it resumes its devices, so b stays suspended
    # until it's killed
    with subtest("a host that suspends is offline at once"):
        b.succeed("systemd-inhibit --list --no-pager | grep -q fleet")
        b.succeed("systemctl suspend")
        a.wait_until_succeeds("! su ${user} -c 'XDG_RUNTIME_DIR=/run/user/1000 fleet get fleet/online' | grep -q '\"b\":{'", timeout=3)
        retry(lambda _: "suspended" in b.send_monitor_command("info status"), timeout=datetime.timedelta(seconds=30))
        b.crash()
  '';
}
