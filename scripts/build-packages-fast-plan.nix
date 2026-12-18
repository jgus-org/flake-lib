select: system: packages:
let
  names = (select packages).build;
  isDerivation =
    name: builtins.typeOf packages.${name} == "set" && (packages.${name}.type or null) == "derivation";
  isNative =
    name: builtins.typeOf packages.${name} == "set" && (packages.${name}.system or null) == system;
  partitioned = builtins.partition (name: isDerivation name && isNative name) names;
in
{
  fast = partitioned.right;
  remainder = partitioned.wrong;
}
