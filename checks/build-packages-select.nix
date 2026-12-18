{
  fastPlanAdapter,
  fastSelectAdapter,
  select,
}:
let
  fastPlan = fastPlanAdapter select;
  fastSelect = fastSelectAdapter select;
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
  testFastPlanAcceptsNativeDerivations = {
    expected = {
      fast = true;
      systems.a = "x86_64-linux";
    };
    expr = fastPlan { a = published "a"; };
  };
  testFastPlanDoesNotForceOtherPassthru = {
    expected = {
      fast = true;
      systems.a = "x86_64-linux";
    };
    expr = fastPlan {
      a = (published "a") // {
        passthru.tests = throw "not part of the fast plan";
      };
    };
  };
  testFastPlanIgnoresExcusedPackages = {
    expected = {
      fast = true;
      systems.a = "x86_64-linux";
    };
    expr = fastPlan {
      a = published "a";
      model = (published "model") // {
        passthru.ciBuildSkip = true;
        system = "aarch64-linux";
      };
    };
  };
  testFastPlanRejectsNestedPackages = {
    expected = {
      fast = false;
      systems.nested = null;
    };
    expr = fastPlan {
      nested.child = published "child";
    };
  };
  testFastPlanRejectsPaths = {
    expected = {
      fast = false;
      systems.path = null;
    };
    expr = fastPlan { path = ../scripts/build-packages-select.nix; };
  };
  testFastPlanRejectsScalars = {
    expected = {
      fast = false;
      systems.scalar = null;
    };
    expr = fastPlan { scalar = "not a derivation"; };
  };
  testFastPlanReportsCrossSystemDerivations = {
    expected = {
      fast = true;
      systems.other = "aarch64-linux";
    };
    expr = fastPlan {
      other = (published "other") // {
        system = "aarch64-linux";
      };
    };
  };
  testFastSelectPreservesAttributeNames = {
    expected = [
      "8bitdo-2c-re"
      "a.b"
    ];
    expr = builtins.attrNames (fastSelect {
      "8bitdo-2c-re" = published "8bitdo-2c-re";
      "a.b" = published "a.b";
    });
  };
  testFastSelectUsesExistingBuildList = {
    expected = [
      "a"
      "z"
    ];
    expr = builtins.attrNames (fastSelect {
      a = published "a";
      model = excused "model";
      z = published "z";
    });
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
  # The gate consumes this as JSON, so its keys and shapes are the contract between this expression and the shell that reads it.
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
