{
  fastPlanAdapter,
  select,
}:
let
  fastPlan = fastPlanAdapter select "x86_64-linux";
  published = name: {
    drvPath = "/nix/store/${name}.drv";
    system = "x86_64-linux";
    type = "derivation";
  };
  excused = name: (published name) // { passthru.ciBuildSkip = true; };
in
{
  testEmptyFamilySelectsNothing = {
    expected = {
      build = [ ];
      skip = [ ];
    };
    expr = select { };
  };
  testEveryPackageIsBuiltWhenNoneIsExcused = {
    expected = {
      build = [
        "a"
        "b"
      ];
      skip = [ ];
    };
    expr = select {
      a = published "a";
      b = published "b";
    };
  };
  testExcusedPackageLeavesItsSiblingsBuilt = {
    expected = {
      build = [
        "a"
        "z"
      ];
      skip = [ "model" ];
    };
    expr = select {
      a = published "a";
      model = excused "model";
      z = published "z";
    };
  };
  testFamilyWithoutPassthruIsBuilt = {
    expected = {
      build = [ "only" ];
      skip = [ ];
    };
    expr = select { only = published "only"; };
  };
  testFastPlanDoesNotForceOtherPassthru = {
    expected = {
      fast = [ "a" ];
      remainder = [ ];
    };
    expr = fastPlan {
      a = (published "a") // {
        passthru.tests = throw "not part of the fast plan";
      };
    };
  };
  testFastPlanIgnoresExcusedPackages = {
    expected = {
      fast = [ "a" ];
      remainder = [ ];
    };
    expr = fastPlan {
      a = published "a";
      model = (published "model") // {
        passthru.ciBuildSkip = true;
        system = "aarch64-linux";
      };
    };
  };
  testFastPlanPreservesAttributeNames = {
    expected = {
      fast = [
        "8bitdo-2c-re"
        "a.b"
      ];
      remainder = [ ];
    };
    expr = fastPlan {
      "8bitdo-2c-re" = published "8bitdo-2c-re";
      "a.b" = published "a.b";
    };
  };
  testFastPlanSplitsNativeDerivationsFromLeftovers = {
    expected = {
      fast = [ "a" ];
      remainder = [
        "nested"
        "other"
        "path"
        "scalar"
      ];
    };
    expr = fastPlan {
      a = published "a";
      nested.child = published "child";
      other = (published "other") // {
        system = "aarch64-linux";
      };
      path = ../scripts/build-packages-select.nix;
      scalar = "not a derivation";
    };
  };
  testOtherPassthruIsNotTheMarker = {
    expected = {
      build = [ "only" ];
      skip = [ ];
    };
    expr = select {
      only = published "only" // {
        passthru.tests = [ ];
      };
    };
  };
  testSelectionDoesNotForceTheRestOfPassthru = {
    expected = {
      build = [ ];
      skip = [ "model" ];
    };
    expr = select {
      model = (published "model") // {
        passthru = {
          ciBuildSkip = true;
          tests = throw "a package's other passthru members are not the gate's business";
        };
      };
    };
  };
  testSelectionSerializesToTheNamesTheGateReads = {
    expected = {
      build = [ "a" ];
      skip = [ "model" ];
    };
    expr = builtins.fromJSON (
      builtins.toJSON (select {
        a = published "a";
        model = excused "model";
      })
    );
  };
}
