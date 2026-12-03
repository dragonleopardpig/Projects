{ writeShellApplication, coreutils, systemd, display ? "20" }:
# x11-run PROGRAM [ARGS...]: run an X11-only program without Xwayland in the compositor.
#
# Umbriel runs with `xwayland = false` (modules/x11-on-demand.nix).  The program runs in
# its own systemd scope that wants xwayland-on-demand.service, an xwayland-satellite on
# :${display}: the first X11 program starts it, and systemd stops it when the last one has
# exited (StopWhenUnneeded).  Everything else on the desktop stays native Wayland.
writeShellApplication {
  name = "x11-run";
  runtimeInputs = [ coreutils systemd ];
  # modules/x11-on-demand.nix starts the X server on this same display.
  passthru = { inherit display; };
  text = ''
    if [ "$#" -eq 0 ]; then
      echo "usage: x11-run PROGRAM [ARGS...]" >&2
      exit 2
    fi
    name=$(systemd-escape -- "$(basename -- "$1")")
    exec systemd-run --user --scope --quiet --collect \
      --unit="x11-$name-$$" \
      --property=Wants=xwayland-on-demand.service \
      --property=After=xwayland-on-demand.service \
      env DISPLAY=:${display} "$@"
  '';
}
