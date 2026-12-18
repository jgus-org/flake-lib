packages:
let
  excused = name: packages.${name}.passthru.ciBuildSkip or false;
in
builtins.removeAttrs packages (builtins.filter excused (builtins.attrNames packages))
