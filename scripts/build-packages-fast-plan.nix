select: system: packages:
let
  names = (select packages).build;
  infos = builtins.listToAttrs (
    map (name: {
      inherit name;
      value =
        let
          value = packages.${name};
          type = builtins.tryEval (value.type or null);
          packageSystem = builtins.tryEval (value.system or null);
        in
        {
          derivation = type.success && type.value == "derivation";
          system =
            if packageSystem.success && builtins.isString packageSystem.value then
              packageSystem.value
            else
              null;
        };
    }) names
  );
  isFast = name: infos.${name}.derivation && infos.${name}.system == system;
  partitioned = builtins.partition isFast names;
in
{
  fast = partitioned.right;
  leftover = partitioned.wrong;
}
