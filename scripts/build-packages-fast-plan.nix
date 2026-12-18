with builtins;
select: system: packages:
let
  partitioned = partition (
    name:
    isAttrs packages.${name}
    && (packages.${name}.type or null) == "derivation"
    && (packages.${name}.system or null) == system
  ) (select packages).build;
in
{
  fast = partitioned.right;
  remainder = partitioned.wrong;
}
