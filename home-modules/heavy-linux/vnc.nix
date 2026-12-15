# `vnc HOST`: view the desktop of HOST, through a wayvnc started over ssh
{ pkgs, ... }:
{
  navi.cheats.tools = ''
    # view the desktop of a host
    vnc <local_host>
  '';
  home.packages = [
    (pkgs.writeShellApplication {
      name = "vnc";
      runtimeInputs = [ pkgs.wlvncc ];
      text = ''
        # forced pty: killing ssh hangs up the remote shell, which then kills
        # wayvnc and locks the session; only the shell gets the SIGHUP, and its
        # trap would wait for a foreground wayvnc to exit, hence the `wait`
        ssh -tt -o ExitOnForwardFailure=yes -L 5900:127.0.0.1:5900 "''${1:?usage: vnc HOST}" \
          'export WAYLAND_DISPLAY=wayland-1; wayvnc 127.0.0.1 5900 & trap "kill $!" HUP; wait; noctalia msg session lock' &
        ssh=$!
        trap 'kill $ssh 2>/dev/null' EXIT
        # the tunnel accepts connections before wayvnc listens; wait for its greeting
        until [ "$(head -c3 2>/dev/null </dev/tcp/127.0.0.1/5900)" = RFB ]; do
          kill -0 $ssh 2>/dev/null
          sleep 0.5
        done
        wlvncc 127.0.0.1 5900
      '';
    })
  ];
}
