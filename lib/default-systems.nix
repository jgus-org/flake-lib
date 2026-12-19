# Default build hosts and per-system output iteration. x86_64-darwin is unavailable in current nixpkgs; a per-flake list would drift silently. Intel macOS remains reachable as a cross-compile or an upstream prebuilt.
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
