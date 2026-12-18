select: packages:
let
  names = (select packages).build;
  infos = builtins.listToAttrs (
    map (name: {
      inherit name;
      value =
        let
          value = packages.${name};
          type = builtins.tryEval (value.type or null);
          system = builtins.tryEval (value.system or null);
        in
        {
          derivation = type.success && type.value == "derivation";
          system = if system.success && builtins.isString system.value then system.value else null;
        };
    }) names
  );
in
{
  fast = builtins.all (name: infos.${name}.derivation) names;
  systems = builtins.mapAttrs (_: info: info.system) infos;
}
