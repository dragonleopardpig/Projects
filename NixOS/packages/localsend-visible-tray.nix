# LocalSend's Linux tray icon is hardcoded white (logo-32-white.png), which
# disappears on the light theme's bar.  The app ships the same logo in teal
# (logo-32.png), readable on light and dark: a copy of the built package with
# that one file swapped, so nothing is recompiled.
{ runCommand, localsend }:

runCommand localsend.name { inherit (localsend) meta version; } ''
  cp -a ${localsend} $out
  chmod -R u+w $out

  img=$out/app/localsend/data/flutter_assets/assets/img
  # Fail the build if an update renames what this relies on.
  grep -aq logo-32-white.png $out/app/localsend/lib/libapp.so
  test -f $img/logo-32-white.png
  cp --remove-destination $img/logo-32.png $img/logo-32-white.png

  # The launcher names its own store path: point it at this copy.  The program
  # finds its data next to the file it runs from.
  substituteInPlace $out/bin/localsend_app --replace-fail ${localsend} $out
''
