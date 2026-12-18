packages:
let
  excused = name: packages.${name}.passthru.ciBuildSkip or false;
  selected = builtins.removeAttrs packages (builtins.filter excused (builtins.attrNames packages));
  names = builtins.attrNames selected;
  packageInfo =
    name:
    let
      value = selected.${name};
      type = builtins.tryEval (value.type or null);
      system = builtins.tryEval (value.system or null);
    in
    {
      derivation = type.success && type.value == "derivation";
      system = if system.success && builtins.isString system.value then system.value else null;
    };
  infos = builtins.listToAttrs (
    map (name: {
      inherit name;
      value = packageInfo name;
    }) names
  );
in
{
  fast = builtins.all (name: infos.${name}.derivation) names;
  systems = builtins.mapAttrs (_: info: info.system) infos;
}
