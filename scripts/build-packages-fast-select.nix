select: packages:
builtins.listToAttrs (
  map (name: {
    inherit name;
    value = packages.${name};
  }) (select packages).build
)
