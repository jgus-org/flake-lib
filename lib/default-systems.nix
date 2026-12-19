# Build hosts a sub-flake produces for, stated once for the flake family, and the per-system output iteration built on them. x86_64-darwin was dropped from nixpkgs, so importing it there fails: a throw on current nixos-unstable, a warning where an abort-on-warn verification build refuses it. Lazy evaluation lets a per-flake list drift until an attribute is forced. Intel macOS remains reachable as a cross-compile or an upstream prebuilt.
with builtins;
let
  defaultSystems = [
    "aarch64-darwin"
    "aarch64-linux"
    "x86_64-linux"
  ];

  defaultLinuxSystems = [
    "aarch64-linux"
    "x86_64-linux"
  ];

  eachSystem =
    systems: f:
    let
      addSystem =
        acc: system:
        let
          outputs = f system;
          merge =
            attrs: attr:
            attrs
            // {
              ${attr} = (attrs.${attr} or { }) // {
                ${system} = outputs.${attr};
              };
            };
        in
        foldl' merge acc (attrNames outputs);
    in
    foldl' addSystem { } systems;
in
{
  inherit defaultLinuxSystems defaultSystems eachSystem;
  eachDefaultLinuxSystem = eachSystem defaultLinuxSystems;
  eachDefaultSystem = eachSystem defaultSystems;
}
