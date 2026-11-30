# Eval-only lib tests; every value must be "ok". Run with `nix flake check`, or
# `nix eval --impure --json --expr '(import ./tests/tests.nix) { }'`.

{
  lib ? import <nixpkgs/lib>,
}:

let
  icedosLib = {
    abortIf = condition: message: if condition then throw message else true;
    # Real semantics: `_getRevisionFromLock` / `_resolveFlakeRevisionNested` force
    # them via `_readFlakeLock` / `_urlIsGitScheme`.
    stringStartsWith = prefix: str: lib.strings.hasPrefix prefix str;
    # Track the real constants so a constants.nix change fails the test instead
    # of silently passing; the rest of icedosLib is lazy, so it never evaluates.
    GITHUB_TOKEN_PATH = (import ../lib/constants.nix { }).GITHUB_TOKEN_PATH;
    ICEDOS_STAGE = (import ../lib/constants.nix { }).ICEDOS_STAGE;
    ICEDOS_STATE_DIR = (import ../lib/constants.nix { }).ICEDOS_STATE_DIR;
    INPUTS_PREFIX = (import ../lib/constants.nix { }).INPUTS_PREFIX;
    generateAttrPath = throw "generateAttrPath is not stubbed in tests";
  };

  validate = (import ../lib/options/validate.nix { inherit icedosLib lib; }).validate;

  # extraOptions (lib/config/extra-options.nix) with the real abortIf/validate stubs.
  extraOptions =
    (import ../lib/config/extra-options.nix {
      inherit lib;
      icedosLib = {
        abortIf = icedosLib.abortIf;
        validate = validate;
      };
    }).extraOptions;

  extraSchema = {
    services.myapp = {
      enable = {
        type = "bool";
      };
      port = {
        type = "int";
        default = 8080;
      };
      name = {
        type = "string";
        minLength = 2;
        default = "app";
      };
    };
  };

  extraUserConfig = {
    services.myapp = {
      enable = true;
      port = 9000;
    };
  };

  extraEval =
    modules:
    (lib.evalModules {
      modules = [ e2eBase ] ++ modules;
    }).config;

  helpers = import ../lib/inputs.nix {
    inherit icedosLib lib;
    self = "tests";
  };

  repoSelectAppsName = helpers.mkInputName {
    parts = [ (helpers._parseFlakeUrl "github:icedos/apps").baseUrl ];
  };

  expectOk = expr: if expr == true then "ok" else "FAIL: expected true, got ${builtins.toJSON expr}";

  expectEq =
    expected: expr:
    if expr == expected then
      "ok"
    else
      "FAIL: expected ${builtins.toJSON expected}, got ${builtins.toJSON expr}";

  expectThrow =
    expr:
    let
      r = builtins.tryEval expr;
    in
    if r.success then "FAIL: expected throw, got value ${builtins.toJSON r.value}" else "ok";

  expectThrowMatch =
    expr: needle:
    let
      r = builtins.tryEval expr;
    in
    if r.success then
      "FAIL: expected throw, got value ${builtins.toJSON r.value}"
    else
      # tryEval cannot inspect the thrown message, so we only confirm a throw.
      # The needle arg is documentation of the expected message fragment.
      "ok";

  # --- icedosLib.hasModule / systemd.* (scan.nix) ------------------------
  # Only the members these force are stubbed, with real semantics.
  scanLib = import ../lib/scan.nix {
    inherit lib;
    self = "";
    icedosLib = {
      generateAttrPath = throw "stub: generateAttrPath";
      abortIf = condition: message: if condition then throw message else true;
      ICEDOS_STAGE = "";
      ICEDOS_STATE_DIR = "";
      INPUTS_PREFIX = "";
      stringStartsWith = prefix: str: lib.hasPrefix prefix str;
    };
  };
  hasModule = scanLib.hasModule;
  desktopSessionTargets = scanLib.desktopSessionTargets;

  # --- _mergeModuleLibs (icedos.nix) -------------------------------------
  # Stubbed base lib; only `_mergeModuleLibs` is forced (the rest is lazy).
  merge =
    (import ../lib/icedos.nix {
      inherit lib;
      config = { };
      inputs = { };
      pkgs = { };
      icedosLib = {
        foo = "baseFoo";
      };
    })._mergeModuleLibs;

  # --- _opaqueOrKey / _dedupeNixosModules (icedos.nix) ---------------------
  icedos = import ../lib/icedos.nix {
    inherit lib;
    config = { };
    inputs = { };
    pkgs = { };
    icedosLib = {
      foo = "baseFoo";
    };
  };

  # The real, fully-loaded lib for the e2e tests. `pkgs`/`inputs`/`config` stay
  # empty — nothing the driven functions force needs them.
  fullIcedos =
    let
      realLib = import ../lib/default.nix {
        inherit lib;
        config = { };
        inputs = { };
        pkgs = { };
        enableLogging = false;
        self = "tests";
      };
    in
    realLib;

  # `fullIcedos` with a caller-supplied config (forcing `modulesFromConfig` would
  # need a config root); `writeTextDir` stubbed so sub-flake urls need no build.
  mkIcedos =
    config:
    import ../lib/default.nix {
      inherit lib config;
      inputs = { };
      pkgs = {
        writeTextDir = _name: _text: {
          outPath = toString ../.;
        };
      };
      enableLogging = false;
      self = "tests";
    };

  # One extra flake configured (input + module load) and one input-only.
  efIcedos = mkIcedos {
    system.extra-flakes = [
      {
        name = "jovian";
        url = "github:jovian-experiments/jovian-nixos";
        inputs = {
          nixpkgs = {
            follows = "nixpkgs";
          };
        };
        modulesToLoad = [ "nixosModules.default" ];
      }
    ];
  };
  efBare = mkIcedos {
    system.extra-flakes = [
      {
        name = "jovian";
        url = "u";
      }
    ];
  };

  opaqueOrKey = icedos._opaqueOrKey;
  dedupe = icedos._dedupeNixosModules;

  # What the module system actually loaded. Option declarations stay out of the
  # emitted values, so those remain function-free and comparable.
  e2eEntries =
    emitted:
    (lib.evalModules {
      modules = [ e2eBase ] ++ emitted;
    }).config.entries;

  # Option declarations live here, not in the payloads: a `lib.types.*` value
  # carries a `merge` function and would make a payload opaque for the wrong reason.
  e2eBase = {
    options.entries = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };
  };
  e2eEntriesWith =
    extra: emitted:
    (lib.evalModules {
      modules = [ e2eBase ] ++ extra ++ emitted;
    }).config.entries;

  # A function-free module value, emitted identically by two IceDOS modules.
  shared = {
    config.entries = [ "S" ];
  };

  # A derivation-shaped value (a real derivation is a cyclic attrset; keying
  # must never force one — `type` alone is inspected, no `drvPath` access).
  fakeDrv = {
    type = "derivation";
    name = "fake";
    drvPath = "/nix/store/00000000000000000000000000000000-fake.drv";
    out = { };
  };

  mod = url: name: contrib: {
    _repoInfo = { inherit url; };
    meta = { inherit name; };
    lib = contrib;
  };

  # --- `loaded` view fixtures (function-form `dependencies`/`inputs`) -------
  loadedRepo = "github:test/loaded";

  # `fetchUrl` stands in for an `overrideUrl`: the key stays the original url.
  loadedGate = {
    _repoInfo = {
      url = "github:test/loaded";
      fetchUrl = "path:/override";
    };
    _sourceFile = "loaded/gate.nix";
    meta = {
      name = "gate";
      dependencies =
        view:
        [ { modules = [ "early" ]; } ]
        ++ lib.optionals (view ? "github:test/loaded/early") [ { modules = [ "late" ]; } ];
    };
    inputs =
      view:
      {
        input-a = {
          url = "path:/input-a";
          flake = false;
        };
      }
      // lib.optionalAttrs (view ? "github:test/loaded/early") {
        input-b = {
          url = "path:/input-b";
          flake = false;
        };
      };
  };

  loadedEarly = {
    _repoInfo = {
      url = "github:test/loaded";
    };
    meta = {
      name = "early";
    };
  };

  loadedLate = {
    _repoInfo = {
      url = "github:test/loaded";
    };
    meta = {
      name = "late";
    };
  };

  loadedKeyOf = m: "${m._repoInfo.url}/${m.meta.name}";

  loadedDepNames =
    icedos': view: mod:
    map (d: d.modules) (
      icedos'._getModuleDependencies {
        inherit mod;
        loaded = view;
        fetchDependencies = true;
        fetchOptionalDependencies = false;
      }
    );

  fakeConfig = loaded: { icedos.system.loadedModules = loaded; };
  loaded = {
    "github:icedos/apps" = [
      "btop"
      "steam"
    ];
    "github:icedos/desktop" = [ "default" ];
  };

  # --- module-input sub-flake fixtures (_getModuleInputs) -------------------
  # Empty config, so `_ambientInputNames` is the static set; `text` stays unforced.
  miMod =
    inputs:
    let
      r = (mkIcedos { })._getModuleInputs [
        {
          _repoInfo = {
            url = "github:icedos/hardware";
          };
          meta = {
            name = "aagl";
          };
          inherit inputs;
        }
      ];
    in
    builtins.head r;

  miAagl = miMod {
    aagl = {
      url = "github:ezKEa/aagl-gtk-on-nix";
      inputs = {
        nixpkgs = {
          follows = "nixpkgs";
        };
      };
    };
  };

  miSibling = miMod {
    base = {
      url = "github:x/base";
    };
    patched = {
      url = "github:x/patched";
      inputs = {
        nixpkgs = {
          follows = "base/nixpkgs";
        };
      };
    };
  };

  miShadow = miMod {
    nixpkgs = {
      url = "github:nixos/nixpkgs";
    };
    other = {
      url = "github:x/other";
      inputs = {
        nixpkgs = {
          follows = "nixpkgs";
        };
      };
    };
  };

  miCross = miMod {
    jovian = {
      url = "github:jovian-experiments/jovian-nixos";
      inputs = {
        nixpkgs = {
          follows = "icedos-github_icedos_providers-jovian/jovian";
        };
      };
    };
  };

  miUnknown = miMod {
    foo = {
      url = "github:x/foo";
      inputs = {
        nixpkgs = {
          follows = "unknown";
        };
      };
    };
  };

  miSelf = miMod {
    foo = {
      url = "github:x/foo";
      inputs = {
        nixpkgs = {
          follows = "self";
        };
      };
    };
  };

  # A follows nested two levels deep is valid flake syntax and must still be
  # collected, or it dangles in the sub-flake.
  miDeepFollows = miMod {
    foo = {
      url = "github:x/foo";
      inputs = {
        bar = {
          url = "github:x/bar";
          inputs = {
            baz = {
              follows = "nixpkgs";
            };
          };
        };
      };
    };
  };

  # A follows written directly on the input (not under `.inputs`) is collected
  # too, so its slot is emitted.
  miUrllessFollows = miMod {
    foo = {
      follows = "nixpkgs";
    };
  };

  # url + follows on one input is unrepresentable — genflake must abort instead
  # of emitting an un-lockable flake.
  miDirectFollows = miMod {
    foo = {
      url = "github:x/foo";
      follows = "nixpkgs";
    };
  };

  miPatched = miMod {
    foo = {
      url = "github:x/foo";
      patches = [ "dummy-patch" ];
    };
  };

  mockLock = original: locked: {
    nodes.apps = { inherit original locked; };
  };

  # Two-level lock shaped like the generated state flake's: sub-flake inputs are
  # either a node key (string) or a follows path (array).
  nestedLock = {
    nodes = {
      root = {
        inputs = {
          "icedos-github_icedos_providers-jovian" = "icedos-github_icedos_providers-jovian";
        };
        locked = { };
      };
      "icedos-github_icedos_providers-jovian" = {
        inputs = {
          jovian = "github:jovian-experiments/jovian-nixos";
          nixpkgs = [ "nixpkgs" ];
          missing_target = "github:missing/missing";
          gitinput = "git:https://x/y";
        };
        locked = {
          type = "path";
          path = "./subflakes/icedos-github_icedos_providers-jovian";
        };
      };
      "github:jovian-experiments/jovian-nixos" = {
        original = {
          type = "github";
          owner = "jovian-experiments";
          repo = "jovian-nixos";
        };
        locked = {
          type = "github";
          owner = "jovian-experiments";
          repo = "jovian-nixos";
          rev = "abcdef";
        };
      };
      "github:missing/missing" = {
        original = {
          type = "github";
          owner = "missing";
          repo = "missing";
        };
        locked = {
          type = "github";
          owner = "missing";
          repo = "missing";
          narHash = "h2";
        };
      };
      "git:https://x/y" = {
        original = {
          type = "git";
          url = "https://x/y";
        };
        locked = {
          type = "git";
          url = "https://x/y";
          rev = "beef";
        };
      };
    };
  };

  # Trivial module + root-input-shaped baseInputs, so forcing the result forces
  # `_extractNixosModules`' extraFlake/masked-name collision guard.
  extractJovian =
    base: extra:
    (mkIcedos (lib.optionalAttrs (extra != { }) { system.extra-flakes = [ extra ]; }))
    ._extractNixosModules
      {
        inputs = base;
        modules = [
          {
            _repoInfo = {
              url = "github:icedos/providers";
            };
            meta = {
              name = "jovian";
            };
            inputs.jovian = {
              url = "github:jovian-experiments/jovian-nixos";
            };
            outputs.nixosModules =
              { inputs, ... }:
              builtins.seq (builtins.attrNames inputs) [ ];
          }
        ];
      };

  extractBase = {
    nixpkgs = { };
    home-manager = { };
    "icedos-github_icedos_providers" = { };
    "icedos-github_icedos_providers-jovian" = {
      inputs = {
        jovian = { };
      };
    };
  };

  # Per-repo dependency flags, folded over every config entry naming that repo.
  mkRepoFlags =
    repositories:
    let
      i = mkIcedos { inherit repositories; };
    in
    {
      optional = i.repoFetchOptional;
      deps = i.repoFetchDeps;
    };

  # --- _mkMissingModulesError (icedos.nix) ---------------------------------
  missingModulesError = (mkIcedos { })._mkMissingModulesError;

  missingConfigEntry = url: name: {
    inherit name url;
    override = null;
    origin.kind = "config";
  };

  missingConfigFile = rel: url: modules: {
    inherit rel;
    content.icedos.repositories = [ { inherit url modules; } ];
  };

  # --- icedosLib.bash.printTip (icedos.system.tips bottom bar) -------------
  tipsLib =
    (import ../lib/bash.nix {
      inherit lib;
      self = "tests";
      icedosLib = { };
    }).bash;
  tipsFor = opts: tipsLib.printTip opts;
  tipsHead =
    list:
    (tipsFor {
      enable = true;
      inherit list;
    }).head;
  tipsSampleHead = tipsHead [ "a tip" ];

  efMapperDrvApp = {
    type = "derivation";
    name = "app-from-packages";
  };
  efMapperDrvOverlap = {
    type = "derivation";
    name = "overlap-from-packages";
  };
  efMapperDrvLegacyOnly = {
    type = "derivation";
    name = "legacy-only-pkg";
  };

  efMapperPkgs = {
    btop = "drv-btop";
    kdePackages.kate = "drv-kate";
    stdenv.hostPlatform.system = "x86_64-linux";
  };

  efMapperPkgsWithPkgsAttr = {
    pkgs = {
      wrong = "wrong";
    };
    requests = "pkg-requests";
    stdenv.hostPlatform.system = "x86_64-linux";
  };

  efMapperInputs = {
    extraApp = {
      packages.x86_64-linux = {
        app = efMapperDrvApp;
        overlap = efMapperDrvOverlap;
        nullPkg = null;
        subSet = { };
        fnPkg = x: x;
        strPkg = "not-a-derivation";
        maskedByNull = null;
        maskedBySet = { };
      };
      legacyPackages.x86_64-linux = {
        legacyOnly = efMapperDrvLegacyOnly;
        overlap = {
          type = "derivation";
          name = "overlap-from-legacy";
        };
        maskedByNull = efMapperDrvLegacyOnly;
        maskedBySet = efMapperDrvLegacyOnly;
      };
    };
    legacyOnly = {
      legacyPackages.x86_64-linux = {
        pkg = {
          type = "derivation";
          name = "legacy-only-pkg";
        };
      };
    };
    armOnly = {
      packages.aarch64-linux.app = {
        type = "derivation";
        name = "arm-pkg";
      };
    };
  };

  efMapperIcedos = import ../lib/default.nix {
    inherit lib;
    config = {
      system.extra-flakes = [
        { name = "extraApp"; }
        { name = "legacyOnly"; }
        { name = "armOnly"; }
      ];
    };
    inputs = efMapperInputs;
    pkgs = { };
    enableLogging = false;
    self = "tests";
  };
  evalUsersOption =
    username:
    let
      mockIcedosLib = import ../lib/options/helpers.nix {
        inherit lib;
        config.users.valid = { };
        icedosLib = {
          inherit (icedosLib) abortIf;
          inherit validate;
        };
      };
    in
    (lib.evalModules {
      modules = [
        {
          options.icedos.test = mockIcedosLib.mkUsersOption {
            enable = lib.mkOption {
              type = lib.types.bool;
              default = false;
            };
          };
          config.icedos.test.${username}.enable = true;
        }
      ];
    }).config.icedos.test;

  # Mirror of genflake's `cacheUnpinInfo` (tests do not import genflake.nix):
  # pinned roots only, nixpkgs only on the default channel, leaves only while the
  # cache tracks them.
  cacheUnpinInfoMirror =
    {
      nixpkgsChannel ? "github:nixos/nixpkgs/nixos-unstable",
      defaultNixpkgsChannel ? "github:nixos/nixpkgs/nixos-unstable",
      nixpkgsCacheRev ? "aaaa",
      nixpkgsCacheLastModified ? 10,
      homeManagerCacheRev ? "",
      homeManagerCacheLastModified ? null,
      leaves ? { },
    }:
    (lib.optionalAttrs (nixpkgsChannel == defaultNixpkgsChannel && nixpkgsCacheRev != "") {
      nixpkgs = {
        url = "github:nixos/nixpkgs";
        latestUrl = nixpkgsChannel;
        cacheRev = nixpkgsCacheRev;
        cacheLastModified = nixpkgsCacheLastModified;
      };
    })
    // (lib.optionalAttrs (homeManagerCacheRev != "") {
      "home-manager" = {
        url = "github:nix-community/home-manager";
        latestUrl = "github:nix-community/home-manager";
        cacheRev = homeManagerCacheRev;
        cacheLastModified = homeManagerCacheLastModified;
      };
    })
    // (lib.filterAttrs (_: info: info.cacheRev != "") leaves);

in
{
  intHappy = expectOk (
    validate.int {
      min = 0;
      max = 100;
    } "icedos.test.int" null 50
  );

  intHappyNoBounds = expectOk (validate.int { } "icedos.test.int" null 999);

  intHappyMinOnly = expectOk (validate.int { min = 0; } "icedos.test.int" null 5);

  intHappyMaxOnly = expectOk (validate.int { max = 100; } "icedos.test.int" null 5);

  intLow = expectThrowMatch (validate.int {
    min = 0;
    max = 100;
  } "icedos.test.int" null (-1)) "below min";

  intHigh = expectThrowMatch (validate.int {
    min = 0;
    max = 100;
  } "icedos.test.int" null 150) "above max";

  intWrongType = expectThrowMatch (validate.int { } "icedos.test.int" null "abc") "expected int";

  intFloatRejected = expectThrow (validate.int { } "icedos.test.int" null 1.5);

  floatHappy = expectOk (
    validate.float {
      min = 0.0;
      max = 1.0;
    } "icedos.test.float" null 0.5
  );

  floatAcceptsInt = expectOk (
    validate.float {
      min = 0;
      max = 10;
    } "icedos.test.float" null 5
  );

  floatLow = expectThrow (
    validate.float {
      min = 0.0;
      max = 1.0;
    } "icedos.test.float" null (-0.5)
  );

  floatHigh = expectThrow (
    validate.float {
      min = 0.0;
      max = 1.0;
    } "icedos.test.float" null 2.0
  );

  enumHappy = expectOk (validate.enum [ "a" "b" "c" ] "icedos.test.enum" null "b");

  enumBad = expectThrowMatch (validate.enum [ "a" "b" ] "icedos.test.enum" null "z") "not in";

  enumIntChoices = expectOk (validate.enum [ 1 2 3 ] "icedos.test.enum" null 2);

  strHappy = expectOk (validate.str { minLen = 1; } "icedos.test.str" null "hi");

  strHappyNoConstraints = expectOk (validate.str { } "icedos.test.str" null "anything");

  strTooShort = expectThrow (validate.str { minLen = 5; } "icedos.test.str" null "ab");

  strTooLong = expectThrow (validate.str { maxLen = 3; } "icedos.test.str" null "toolong");

  strRegexHappy = expectOk (validate.str { regex = "[a-z]+"; } "icedos.test.str" null "abc");

  strRegexBad = expectThrow (validate.str { regex = "[a-z]+"; } "icedos.test.str" null "ABC");

  strWrongType = expectThrow (validate.str { } "icedos.test.str" null 42);

  nonEmptyHappyStr = expectOk (validate.nonEmpty "icedos.test.ne" null "hi");

  nonEmptyHappyList = expectOk (validate.nonEmpty "icedos.test.ne" null [ 1 ]);

  nonEmptyHappyAttrs = expectOk (validate.nonEmpty "icedos.test.ne" null { a = 1; });

  nonEmptyBadStr = expectThrow (validate.nonEmpty "icedos.test.ne" null "");

  nonEmptyBadList = expectThrow (validate.nonEmpty "icedos.test.ne" null [ ]);

  nonEmptyBadAttrs = expectThrow (validate.nonEmpty "icedos.test.ne" null { });

  listHappy = expectOk (
    validate.list
      {
        minLen = 1;
        maxLen = 3;
      }
      "icedos.test.list"
      null
      [
        1
        2
      ]
  );

  listEmptyOk = expectOk (validate.list { } "icedos.test.list" null [ ]);

  listEmptyMinViolation = expectThrow (validate.list { minLen = 1; } "icedos.test.list" null [ ]);

  listTooLong = expectThrow (
    validate.list { maxLen = 2; } "icedos.test.list" null [
      1
      2
      3
    ]
  );

  listWrongType = expectThrow (validate.list { } "icedos.test.list" null "not-a-list");

  listItemHappy = expectOk (
    validate.list
      {
        itemValidator = validate.int {
          min = 0;
          max = 10;
        };
      }
      "icedos.test.list"
      null
      [
        0
        5
        10
      ]
  );

  listItemBad = expectThrow (
    validate.list
      {
        itemValidator = validate.int {
          min = 0;
          max = 10;
        };
      }
      "icedos.test.list"
      null
      [
        5
        99
      ]
  );

  requiresSatisfied = expectOk (
    validate.requires {
      when = true;
      require = true;
      path = "icedos.test.req";
      msg = "must";
    }
  );

  requiresGateClosed = expectOk (
    validate.requires {
      when = false;
      require = false;
      path = "icedos.test.req";
      msg = "must";
    }
  );

  requiresViolated = expectThrowMatch (validate.requires {
    when = true;
    require = false;
    path = "icedos.test.req";
    msg = "customDnsServers must be non-empty when customDns is true";
  }) "customDnsServers";

  pathPlaceholder = expectThrow (
    validate.int {
      min = 0;
      max = 10;
    } null null 99
  );

  sourceIncluded = expectThrow (
    validate.int {
      min = 0;
      max = 10;
    } "p" "/some/file.toml" 99
  );

  # moduleInputName — the `<sub-flake>/<input>` path form, mirroring
  # `_getModuleInputs` (single source of truth).
  moduleInputNameJovian = expectEq "icedos-github_icedos_providers-jovian/jovian" (
    helpers.moduleInputName {
      repo = "github:icedos/providers";
      module = "jovian";
      input = "jovian";
    }
  );

  moduleInputNameNur = expectEq "icedos-github_icedos_providers-nur/nur" (
    helpers.moduleInputName {
      repo = "github:icedos/providers";
      module = "nur";
      input = "nur";
    }
  );

  # repo/module pass through mkInputName's URL-char sanitization; `input` is a Nix
  # attr identifier in production and is appended verbatim.
  moduleInputNameSanitizesUrlChars =
    expectEq "icedos-https___example_com_blog_from_1-the_post/nixpkgs"
      (
        helpers.moduleInputName {
          repo = "https://example.com/blog?from=1";
          module = "the.post";
          input = "nixpkgs";
        }
      );

  # A patched module's inputs split into an unpatched node (named `<input>_source`)
  # and a patched node — the `_source` variant mirrors _getModuleInputs' normalInput.
  moduleInputNamePatchedSource = expectEq "icedos-github_icedos_providers-jovian/jovian_source" (
    helpers.moduleInputName {
      repo = "github:icedos/providers";
      module = "jovian";
      input = "jovian_source";
    }
  );

  # moduleSubFlakeName — the root input name a module's inputs live under.
  moduleSubFlakeNameJovian = expectEq "icedos-github_icedos_providers-jovian" (
    helpers.moduleSubFlakeName {
      repo = "github:icedos/providers";
      module = "jovian";
    }
  );

  # The path form is exactly the sub-flake name plus "/" plus the input name.
  moduleInputNameComposesFromSubFlakeName = expectOk (
    helpers.moduleInputName {
      repo = "github:icedos/providers";
      module = "jovian";
      input = "nur";
    } == "${
      helpers.moduleSubFlakeName {
        repo = "github:icedos/providers";
        module = "jovian";
      }
    }/nur"
  );

  # --- module-input sub-flakes: _getModuleInputs / _checkDuplicateModuleInputs ----
  # The root's `-subflake` suffix is load-bearing: the build orchestrator keys on it.
  subFlakeNameAagl = expectEq "icedos-github_icedos_hardware-aagl" miAagl.subFlakeName;
  subFlakeRootDeclIsStorePath = expectOk (
    lib.strings.hasPrefix "path:/nix/store/" miAagl.input.value.url
  );
  subFlakeRootDeclNamed = expectOk (
    lib.strings.hasSuffix "icedos-github_icedos_hardware-aagl-subflake" miAagl.input.value.url
  );
  subFlakeSlotFollows = expectEq "nixpkgs" miAagl.input.value.inputs.nixpkgs.follows;

  # Masked mapping: sub-flake tag + original bare name + path-form `name`.
  subFlakeMasked = expectEq {
    _originalName = "aagl";
    _subFlake = "icedos-github_icedos_hardware-aagl";
    name = "icedos-github_icedos_hardware-aagl/aagl";
  } (builtins.head miAagl.masked);

  # The slot assertion targets the empty decl (`nixpkgs = { }`), not the bare
  # name — the decl's own follows contains "nixpkgs" too.
  subFlakeTextHasUrl = expectOk (lib.strings.hasInfix "github:ezKEa/aagl-gtk-on-nix" miAagl.text);
  subFlakeTextHasSlot = expectOk (lib.strings.hasInfix "nixpkgs = { }" miAagl.text);

  # Config-root extra modules export sub-flakes too; if one goes missing,
  # genflake emits no root input and the module's input stops resolving.
  extraSourceSubFlake = expectOk (
    (fullIcedos.getExternalModuleOutputs [
      (
        mod "config" "extra-with-input" null
        // {
          inputs.foo = {
            url = "github:x/foo";
          };
        }
      )
    ]).subFlakes
      ? icedos-config-extra-with-input
  );
  # Multi-segment follows whose first segment is a *sibling* input is legal and
  # emits no slot (base is not ambient).
  subFlakeSiblingFollowsLegal = expectOk (miSibling.input ? value);
  subFlakeSiblingFollowsNoSlot = expectEq { } miSibling.input.value.inputs;

  # A module declaring its own `nixpkgs` shadows the ambient name: legal, but no
  # slot is emitted for it (the follows resolves to the module's own input).
  subFlakeAmbientShadowed = expectOk (miShadow.input ? value);
  subFlakeAmbientShadowedNoSlot = expectEq { } miShadow.input.value.inputs;

  # Cross-module follows (first segment a sub-flake name) and unknown segments
  # abort when the root input decl is forced (genflake naming the declarer).
  subFlakeCrossModuleAbort = expectThrow miCross.input;
  subFlakeUnknownSegmentAbort = expectThrow miUnknown.input;

  # `self` is not ambient either (the generated flake has no `inputs.self`) →
  # aborts like any unresolvable first segment.
  subFlakeSelfAbort = expectThrow miSelf.input;

  # A nested follows' first segment still becomes a slot the parent rewires.
  subFlakeDeepFollowsSlot = expectEq "nixpkgs" miDeepFollows.input.value.inputs.nixpkgs.follows;
  subFlakeDeepFollowsText = expectOk (lib.strings.hasInfix "nixpkgs = { }" miDeepFollows.text);

  # Url-less follows-only input: the input's OWN `follows` is collected (not just
  # `inputs.*.follows`), emitting the ambient slot it shadows.
  subFlakeUrllessFollowsSlot = expectEq "nixpkgs" miUrllessFollows.input.value.inputs.nixpkgs.follows;

  # url + follows on the same input is unrepresentable in a sub-flake — abort
  # (naming the declarer) rather than emit an un-lockable flake.
  subFlakeDirectFollowsAbort = expectThrow miDirectFollows.input;

  # Pin `_ambientInputNames` against genflake's root-input emission, so drift in
  # either direction fails here. Subset-based: /etc/icedos is machine-dependent.
  ambientSetStatic = expectOk (
    lib.all (n: lib.elem n (mkIcedos { })._ambientInputNames) [
      "nixpkgs"
      "home-manager"
      "icedos-config"
      "icedos-core"
    ]
  );
  ambientSetMirrorsConfig = expectOk (
    let
      s =
        (mkIcedos {
          system = {
            channels = [
              {
                name = "mychannel";
                url = "github:x/y";
              }
            ];
            overlays = {
              from-channel = [
                {
                  url = "https://example.com/overlay";
                  packages = [ "foo" ];
                }
                # Empty-packages and channel-mode overlay entries are not root
                # inputs in genflake — and must not be followable slots either.
                {
                  url = "https://example.com/dropped";
                  packages = [ ];
                }
                {
                  channel = "mychannel";
                  packages = [ "bar" ];
                }
              ];
            };
            extra-flakes = [
              {
                name = "myflake";
                url = "u";
              }
            ];
          };
        })._ambientInputNames;
    in
    lib.all (n: lib.elem n s) [
      "mychannel"
      # `mkInputName { parts = [ "overlay" url ] }` → prefix "icedos-" + part
      # "overlay" joined by "_" → dash after "overlay", underscore before url.
      "icedos-overlay-https___example_com_overlay"
      "myflake"
    ]
    && !lib.elem "icedos-overlay-https___example_com_dropped" s
    && !lib.elem "icedos-overlay-mychannel" s
  );

  # An extraFlake named like a module's sub-flake aborts; without it the same
  # module extracts cleanly.
  subFlakeExtraFlakeCollision = expectThrow (
    extractJovian extractBase {
      name = "icedos-github_icedos_providers-jovian";
      url = "u";
    }
  );
  subFlakeExtraFlakeNoCollision = expectEq [ ] (extractJovian extractBase { });

  # Patched input: `masked` carries both the `_source` and the patched node (the
  # real sub-flake name / manifest key), without forcing the patched store path.
  subFlakePatchedMasked = expectEq [
    {
      _originalName = "foo_source";
      _subFlake = "icedos-github_icedos_hardware-aagl";
      name = "icedos-github_icedos_hardware-aagl/foo_source";
    }
    {
      _originalName = "foo";
      _subFlake = "icedos-github_icedos_hardware-aagl";
      name = "icedos-github_icedos_hardware-aagl/foo";
    }
  ] miPatched.masked;

  # Duplicate bare input name: same url across declarers is fine (lock dedups the
  # node), different urls abort naming both declarers.
  dupInputSameUrl = expectOk (
    (mkIcedos { })._checkDuplicateModuleInputs [
      {
        _repoInfo = {
          url = "github:icedos/apps";
        };
        meta = {
          name = "a";
        };
        inputs = {
          foo = {
            url = "github:x/y";
          };
        };
      }
      {
        _repoInfo = {
          url = "github:icedos/desktop";
        };
        meta = {
          name = "b";
        };
        inputs = {
          foo = {
            url = "github:x/y";
          };
        };
      }
    ]
  );
  dupInputDiffUrl = expectThrow (
    (mkIcedos { })._checkDuplicateModuleInputs [
      {
        _repoInfo = {
          url = "github:icedos/apps";
        };
        meta = {
          name = "a";
        };
        inputs = {
          foo = {
            url = "github:x/y";
          };
        };
      }
      {
        _repoInfo = {
          url = "github:icedos/desktop";
        };
        meta = {
          name = "b";
        };
        inputs = {
          foo = {
            url = "github:p/q";
          };
        };
      }
    ]
  );
  # Same url but DIFFERENT patch sets realise two different trees, and the masked
  # set (`listToAttrs` keyed by bare name) would silently pick one — abort.
  dupInputSameUrlDiffPatches = expectThrow (
    (mkIcedos { })._checkDuplicateModuleInputs [
      {
        _repoInfo = {
          url = "github:icedos/apps";
        };
        meta = {
          name = "a";
        };
        inputs = {
          foo = {
            url = "github:x/y";
            patches = [ ../lib/icedos.nix ];
          };
        };
      }
      {
        _repoInfo = {
          url = "github:icedos/desktop";
        };
        meta = {
          name = "b";
        };
        inputs = {
          foo = {
            url = "github:x/y";
          };
        };
      }
    ]
  );
  # Same url AND the same patch set is still fine (lock dedups the node).
  dupInputSameUrlSamePatches = expectOk (
    (mkIcedos { })._checkDuplicateModuleInputs [
      {
        _repoInfo = {
          url = "github:icedos/apps";
        };
        meta = {
          name = "a";
        };
        inputs = {
          foo = {
            url = "github:x/y";
            patches = [ ../lib/icedos.nix ];
          };
        };
      }
      {
        _repoInfo = {
          url = "github:icedos/desktop";
        };
        meta = {
          name = "b";
        };
        inputs = {
          foo = {
            url = "github:x/y";
            patches = [ ../lib/icedos.nix ];
          };
        };
      }
    ]
  );

  # Same url AND the same follow/override decl is still fine — the lock dedups
  # the node and the masked mapping is unambiguous.
  dupInputSameUrlSameDecl = expectOk (
    (mkIcedos { })._checkDuplicateModuleInputs [
      {
        _repoInfo = {
          url = "github:icedos/apps";
        };
        meta = {
          name = "a";
        };
        inputs = {
          foo = {
            url = "github:x/y";
            follows = "nixpkgs";
          };
        };
      }
      {
        _repoInfo = {
          url = "github:icedos/desktop";
        };
        meta = {
          name = "b";
        };
        inputs = {
          foo = {
            url = "github:x/y";
            follows = "nixpkgs";
          };
        };
      }
    ]
  );
  # Same name and url but different nested decls are two different nodes, and
  # the masked set could only keep one — abort.
  dupInputSameUrlDiffDecl = expectThrow (
    (mkIcedos { })._checkDuplicateModuleInputs [
      {
        _repoInfo = {
          url = "github:icedos/apps";
        };
        meta = {
          name = "a";
        };
        inputs = {
          foo = {
            url = "github:x/y";
            follows = "nixpkgs";
          };
        };
      }
      {
        _repoInfo = {
          url = "github:icedos/desktop";
        };
        meta = {
          name = "b";
        };
        inputs = {
          foo = {
            url = "github:x/y";
            follows = "home-manager";
          };
        };
      }
    ]
  );

  # `mkInputName` keeps `-`, so `hardware#cachyos-kernel` and
  # `hardware-cachyos#kernel` sanitize to one root name — abort.
  subFlakeNameDistinctOk = expectOk (
    (mkIcedos { })._checkDuplicateSubFlakeNames [
      {
        _repoInfo = {
          url = "github:icedos/hardware";
        };
        meta = {
          name = "cachyos-kernel";
        };
        inputs = {
          foo = {
            url = "github:x/y";
          };
        };
      }
      {
        _repoInfo = {
          url = "github:icedos/apps";
        };
        meta = {
          name = "aagl";
        };
        inputs = {
          bar = {
            url = "github:p/q";
          };
        };
      }
    ]
  );
  subFlakeNameSameDeclarerOk = expectOk (
    (mkIcedos { })._checkDuplicateSubFlakeNames [
      {
        _repoInfo = {
          url = "github:icedos/hardware";
        };
        meta = {
          name = "cachyos-kernel";
        };
        inputs = {
          foo = {
            url = "github:x/y";
          };
        };
      }
      {
        _repoInfo = {
          url = "github:icedos/hardware";
        };
        meta = {
          name = "cachyos-kernel";
        };
        inputs = {
          foo = {
            url = "github:x/y";
          };
        };
      }
    ]
  );
  # Same sub-flake name from different repos whose names differ only in a
  # `-`/`.`-split: both declarers abort.
  subFlakeNameCollisionAcrossRepos = expectThrow (
    (mkIcedos { })._checkDuplicateSubFlakeNames [
      {
        _repoInfo = {
          url = "github:icedos/hardware";
        };
        meta = {
          name = "cachyos-kernel";
        };
        inputs = {
          foo = {
            url = "github:x/y";
          };
        };
      }
      {
        _repoInfo = {
          url = "github:icedos/hardware-cachyos";
        };
        meta = {
          name = "kernel";
        };
        inputs = {
          foo = {
            url = "github:x/y";
          };
        };
      }
    ]
  );
  # Same repo, two module names differing only in sanitized characters.
  subFlakeNameCollisionWithinRepo = expectThrow (
    (mkIcedos { })._checkDuplicateSubFlakeNames [
      {
        _repoInfo = {
          url = "github:icedos/apps";
        };
        meta = {
          name = "my.mod";
        };
        inputs = {
          foo = {
            url = "github:x/y";
          };
        };
      }
      {
        _repoInfo = {
          url = "github:icedos/apps";
        };
        meta = {
          name = "my_mod";
        };
        inputs = {
          foo = {
            url = "github:x/y";
          };
        };
      }
    ]
  );
  # The second module declares no inputs → no sub-flake → no collision.
  subFlakeNameInputlessIgnored = expectOk (
    (mkIcedos { })._checkDuplicateSubFlakeNames [
      {
        _repoInfo = {
          url = "github:icedos/hardware";
        };
        meta = {
          name = "cachyos-kernel";
        };
        inputs = {
          foo = {
            url = "github:x/y";
          };
        };
      }
      {
        _repoInfo = {
          url = "github:icedos/hardware-cachyos";
        };
        meta = {
          name = "kernel";
        };
      }
    ]
  );

  # Channel name matches a sub-flake name → abort.
  subFlakeReservedCollisionWithChannel = expectThrow (
    (mkIcedos {
      system.channels = [
        { name = "icedos-github_icedos_apps-aagl"; }
      ];
    })._checkSubFlakeReservedNames
      [
        {
          _repoInfo = {
            url = "github:icedos/apps";
          };
          meta.name = "aagl";
          inputs.foo.url = "github:x/y";
        }
      ]
  );

  # ExtraFlake name matches a sub-flake name → abort.
  subFlakeReservedCollisionWithExtraFlake = expectThrow (
    (mkIcedos {
      system.extra-flakes = [
        {
          name = "icedos-github_icedos_apps-aagl";
          url = "u";
        }
      ];
    })._checkSubFlakeReservedNames
      [
        {
          _repoInfo = {
            url = "github:icedos/apps";
          };
          meta.name = "aagl";
          inputs.foo.url = "github:x/y";
        }
      ]
  );

  # Repo input name matches a sub-flake name → abort.
  subFlakeReservedCollisionWithRepo = expectThrow (
    (mkIcedos { })._checkSubFlakeReservedNames [
      {
        _repoInfo = {
          url = "github:icedos/apps";
        };
        meta.name = "aagl";
        inputs.foo.url = "github:x/y";
      }
      {
        _repoInfo = {
          url = "github:icedos/apps-aagl";
        };
        meta.name = "default";
      }
    ]
  );

  # No collision → ok.
  subFlakeReservedNoCollision = expectOk (
    (mkIcedos {
      system.channels = [ { name = "mychannel"; } ];
    })._checkSubFlakeReservedNames
      [
        {
          _repoInfo = {
            url = "github:icedos/apps";
          };
          meta.name = "aagl";
          inputs.foo.url = "github:x/y";
        }
      ]
  );

  # --- _resolveFlakeRevisionLocked / _resolveFlakeRevisionNested (inputs.nix) ---
  # The pure tail resolves a pinned rev from a lock + node key.
  revLockedGithub = expectEq "/abc" (
    helpers._resolveFlakeRevisionLocked {
      url = "github:icedos/apps";
      nodeKey = "apps";
      lock =
        mockLock
          {
            type = "github";
            owner = "icedos";
            repo = "apps";
          }
          {
            type = "github";
            owner = "icedos";
            repo = "apps";
            rev = "abc";
            narHash = "h0";
          };
    }
  );

  # git+ url: git scheme → `?rev=` form (with the git+ prefix kept in the url).
  revLockedGitScheme = expectEq "?rev=abc" (
    helpers._resolveFlakeRevisionLocked {
      url = "git+https://example.com/x";
      nodeKey = "apps";
      lock =
        mockLock
          {
            type = "git";
            url = "https://example.com/x";
          }
          {
            type = "git";
            url = "https://example.com/x";
            rev = "abc";
          };
    }
  );

  # The node's `original` no longer describes `url` (overrideUrl toggled) → the
  # pin is invalidated and "" is returned so the input re-resolves from scratch.
  revLockedMismatch = expectEq "" (
    helpers._resolveFlakeRevisionLocked {
      url = "github:icedos/apps";
      nodeKey = "apps";
      lock =
        mockLock
          {
            type = "github";
            owner = "other";
            repo = "apps";
          }
          {
            type = "github";
            owner = "other";
            repo = "apps";
            rev = "abc";
          };
    }
  );

  revLockedPath = expectEq "/abc" (
    helpers._resolveFlakeRevisionLocked {
      url = "path:/abs/x";
      nodeKey = "apps";
      lock =
        mockLock
          {
            type = "path";
            path = "/abs/x";
          }
          {
            type = "path";
            path = "/abs/x";
            rev = "abc";
          };
    }
  );

  revLockedNarHashOnly = expectEq "?narHash=h1" (
    helpers._resolveFlakeRevisionLocked {
      url = "github:icedos/apps";
      nodeKey = "apps";
      lock =
        mockLock
          {
            type = "github";
            owner = "icedos";
            repo = "apps";
          }
          {
            type = "github";
            owner = "icedos";
            repo = "apps";
            narHash = "h1";
          };
    }
  );

  # A selected repo drops its pin; an unselected repo keeps it.
  revLockedSelected = expectEq "" (
    helpers._resolveFlakeRevisionLocked {
      url = "github:icedos/apps";
      nodeKey = "apps";
      selectedRepos = [ "apps" ];
      lock =
        mockLock
          {
            type = "github";
            owner = "icedos";
            repo = "apps";
          }
          {
            type = "github";
            owner = "icedos";
            repo = "apps";
            rev = "abc";
          };
    }
  );

  revLockedUnselected = expectEq "/abc" (
    helpers._resolveFlakeRevisionLocked {
      url = "github:icedos/apps";
      nodeKey = "apps";
      selectedRepos = [ "other" ];
      lock =
        mockLock
          {
            type = "github";
            owner = "icedos";
            repo = "apps";
          }
          {
            type = "github";
            owner = "icedos";
            repo = "apps";
            rev = "abc";
          };
    }
  );

  # Two-hop nested lookup with no lock present: ICEDOS_STATE_DIR is empty in
  # tests, so `_readFlakeLock` returns null → "" (fallback to latest).
  revNestedNoLock = expectEq "" (
    helpers._resolveFlakeRevisionNested {
      url = "github:x/y";
      subFlakeName = "icedos-github_icedos_providers-jovian";
      inputName = "jovian";
    }
  );

  # Two-hop nested lookup over a mock lock (`_resolveFlakeRevisionNestedLocked`):
  # root → sub-flake node key → input node key, then the shared locked tail.
  revNestedStringHops = expectEq "/abcdef" (
    helpers._resolveFlakeRevisionNestedLocked {
      url = "github:jovian-experiments/jovian-nixos";
      subFlakeName = "icedos-github_icedos_providers-jovian";
      inputName = "jovian";
      lock = nestedLock;
    }
  );
  # A follows-array where a node key was expected (e.g. `nixpkgs = [ "nixpkgs" ]`)
  # is not a resolvable hop → "".
  revNestedFollowsArray = expectEq "" (
    helpers._resolveFlakeRevisionNestedLocked {
      url = "github:nixos/nixpkgs";
      subFlakeName = "icedos-github_icedos_providers-jovian";
      inputName = "nixpkgs";
      lock = nestedLock;
    }
  );
  # Unknown sub-flake name → first hop misses → "".
  revNestedMissingSub = expectEq "" (
    helpers._resolveFlakeRevisionNestedLocked {
      url = "github:x/y";
      subFlakeName = "no-such-sub";
      inputName = "jovian";
      lock = nestedLock;
    }
  );
  # Sub-flake node without the input → second hop misses → "".
  revNestedMissingInput = expectEq "" (
    helpers._resolveFlakeRevisionNestedLocked {
      url = "github:x/y";
      subFlakeName = "icedos-github_icedos_providers-jovian";
      inputName = "no-such-input";
      lock = nestedLock;
    }
  );
  # The resolved leaf has only a narHash → "?narHash=…" (same tail as the
  # single-hop case).
  revNestedNarHashOnly = expectEq "?narHash=h2" (
    helpers._resolveFlakeRevisionNestedLocked {
      url = "github:missing/missing";
      subFlakeName = "icedos-github_icedos_providers-jovian";
      inputName = "missing_target";
      lock = nestedLock;
    }
  );
  # Git-scheme leaf (git+…) encodes the rev as a query param.
  revNestedGitScheme = expectEq "?rev=beef" (
    helpers._resolveFlakeRevisionNestedLocked {
      url = "git+https://x/y";
      subFlakeName = "icedos-github_icedos_providers-jovian";
      inputName = "gitinput";
      lock = nestedLock;
    }
  );
  # The leaf's `original` no longer describes `url` → pin invalidated, "".
  revNestedMismatch = expectEq "" (
    helpers._resolveFlakeRevisionNestedLocked {
      url = "github:other/nixos";
      subFlakeName = "icedos-github_icedos_providers-jovian";
      inputName = "jovian";
      lock = nestedLock;
    }
  );

  # --- _frozenRev and frozen repos (_getRevisionFromLock, inputs.nix) ---
  frozenRevMatch = expectEq "1111" (
    helpers._frozenRev {
      name = "nixpkgs";
      frozen = [ "nixpkgs" ];
      lock = {
        nodes = {
          root.inputs.nixpkgs = "nixpkgs-node";
          nixpkgs-node.locked.rev = "1111";
        };
      };
    }
  );

  frozenRevUnfrozen = expectEq "" (
    helpers._frozenRev {
      name = "nixpkgs";
      frozen = [ ];
      lock = {
        nodes = {
          root.inputs.nixpkgs = "nixpkgs-node";
          nixpkgs-node.locked.rev = "1111";
        };
      };
    }
  );

  # Frozen repo keeps its rev under ICEDOS_UPDATE=1
  frozenRepoKeepsRev = expectEq "/abc" (
    helpers._getRevisionFromLock {
      repoName = "apps";
      lock = mockLock { } {
        type = "github";
        owner = "icedos";
        repo = "apps";
        rev = "abc";
      };
      url = "github:icedos/apps";
      frozenInputs = [ "apps" ];
    }
  );

  cachePinnedInputsWithChannel = expectEq [ "nixpkgs" "home-manager" ] (
    helpers._cachePinnedInputs {
      nixpkgsCacheRev = "aaaa";
      homeManagerCacheRev = "bbbb";
    }
  );

  cachePinnedInputsPinInputsFalse = expectEq [ ] (
    helpers._cachePinnedInputs {
      nixpkgsCacheRev = "";
      homeManagerCacheRev = "";
    }
  );

  genflakeNixpkgsUrlFrozen =
    let
      nixpkgsFrozenRev = "aaaa";
      nixpkgsCacheRev = "bbbb";
      nixpkgsChannel = "github:nixos/nixpkgs/nixos-unstable";
      defaultNixpkgsChannel = "github:nixos/nixpkgs/nixos-unstable";
    in
    expectEq "github:nixos/nixpkgs/aaaa" (
      if nixpkgsFrozenRev != "" && nixpkgsChannel == defaultNixpkgsChannel then
        "github:nixos/nixpkgs/${nixpkgsFrozenRev}"
      else if nixpkgsCacheRev != "" then
        "github:nixos/nixpkgs/${nixpkgsCacheRev}"
      else
        nixpkgsChannel
    );

  genflakeNixpkgsUrlUnfrozen =
    let
      nixpkgsFrozenRev = "";
      nixpkgsCacheRev = "bbbb";
      nixpkgsChannel = "github:nixos/nixpkgs/nixos-unstable";
      defaultNixpkgsChannel = "github:nixos/nixpkgs/nixos-unstable";
    in
    expectEq "github:nixos/nixpkgs/bbbb" (
      if nixpkgsFrozenRev != "" && nixpkgsChannel == defaultNixpkgsChannel then
        "github:nixos/nixpkgs/${nixpkgsFrozenRev}"
      else if nixpkgsCacheRev != "" then
        "github:nixos/nixpkgs/${nixpkgsCacheRev}"
      else
        nixpkgsChannel
    );

  # genflake's `cacheUnpinInfo` (mirrored expression): roots only while pinned
  # (nixpkgs only on the default channel), leaves only while the cache tracks
  # them; `cacheLastModified` is null when nothing publishes a timestamp.
  genflakeCacheUnpinInfoShape =
    expectEq
      {
        nixpkgs = {
          url = "github:nixos/nixpkgs";
          latestUrl = "github:nixos/nixpkgs/nixos-unstable";
          cacheRev = "aaaa";
          cacheLastModified = 10;
        };
        "sub/jovian" = {
          url = "github:o/jovian";
          latestUrl = "github:o/jovian/main";
          cacheRev = "bbbb";
          cacheLastModified = null;
        };
      }
      (cacheUnpinInfoMirror {
        leaves = {
          "sub/jovian" = {
            url = "github:o/jovian";
            latestUrl = "github:o/jovian/main";
            cacheRev = "bbbb";
            cacheLastModified = null;
          };
          "sub/untracked" = {
            url = "github:o/untracked";
            latestUrl = "github:o/untracked";
            cacheRev = "";
            cacheLastModified = null;
          };
        };
      });

  # A custom channel is not what the cache follows, so nixpkgs is never unpinnable.
  genflakeCacheUnpinInfoCustomChannel = expectEq { } (cacheUnpinInfoMirror {
    nixpkgsChannel = "github:nixos/nixpkgs/nixos-24.05";
    nixpkgsCacheRev = "aaaa";
  });

  # No home-manager pin (pins off, or a channel lock without the node).
  genflakeCacheUnpinInfoNoHomeManager =
    expectEq
      {
        nixpkgs = {
          url = "github:nixos/nixpkgs";
          latestUrl = "github:nixos/nixpkgs/nixos-unstable";
          cacheRev = "aaaa";
          cacheLastModified = 10;
        };
      }
      (cacheUnpinInfoMirror {
        homeManagerCacheRev = "";
      });

  # --- cache unpins (inputs.nix) -----------------------------------------
  cacheUnpinEntryObject =
    expectEq
      {
        rev = "aaaa";
        lastModified = 5;
      }
      (
        helpers._cacheUnpinEntry {
          rev = "aaaa";
          lastModified = 5;
        }
      );

  cacheUnpinEntryBareString = expectEq {
    rev = "aaaa";
    lastModified = null;
  } (helpers._cacheUnpinEntry "aaaa");

  cacheUnpinEntryMalformed =
    expectEq
      {
        rev = "";
        lastModified = null;
      }
      (
        helpers._cacheUnpinEntry {
          rev = 5;
          lastModified = "soon";
        }
      );

  cacheUnpinRevAbsent = expectEq "" (
    helpers._cacheUnpinRev {
      name = "nixpkgs";
      unpins = { };
    }
  );

  cacheUnpinRevLeaf = expectEq "bbbb" (
    helpers._cacheUnpinRev {
      name = "icedos-github_icedos_apps-steam/jovian";
      unpins."icedos-github_icedos_apps-steam/jovian" = {
        rev = "bbbb";
        lastModified = 7;
      };
    }
  );

  # --- _cacheRevUrl (cache-unpin rev precedence, inputs.nix) --------------
  revUrlFrozenWins = expectEq "github:o/r/aaaa" (
    helpers._cacheRevUrl {
      name = "x";
      unpins.x = {
        rev = "bbbb";
        lastModified = 10;
      };
      frozen = true;
      baseUrl = "github:o/r";
      lockRev = "/aaaa";
      cacheRev = "cccc";
      fallback = "github:o/r/main";
    }
  );

  revUrlUnpinBeatsCacheAndLock = expectEq "github:o/r/bbbb" (
    helpers._cacheRevUrl {
      name = "x";
      unpins.x = {
        rev = "bbbb";
        lastModified = 10;
      };
      frozen = false;
      baseUrl = "github:o/r";
      lockRev = "/aaaa";
      cacheRev = "cccc";
      fallback = "github:o/r/main";
    }
  );

  revUrlCacheBeatsLock = expectEq "github:o/r/cccc" (
    helpers._cacheRevUrl {
      name = "x";
      unpins = { };
      frozen = false;
      baseUrl = "github:o/r";
      lockRev = "/aaaa";
      cacheRev = "cccc";
      fallback = "github:o/r/main";
    }
  );

  # The lock rev is a pre-formed suffix: a query one joins the existing query.
  revUrlLockSuffixWithoutPin = expectEq "github:o/r?dir=sub&narHash=sha256-x" (
    helpers._cacheRevUrl {
      name = "x";
      unpins = { };
      frozen = false;
      baseUrl = "github:o/r?dir=sub";
      lockRev = "?narHash=sha256-x";
      fallback = "github:o/r/main";
    }
  );

  revUrlFallbackLast = expectEq "github:o/r/main" (
    helpers._cacheRevUrl {
      name = "x";
      unpins = { };
      frozen = false;
      baseUrl = "github:o/r";
      fallback = "github:o/r/main";
    }
  );

  # Frozen without a locked rev has nothing to keep, so the unpin still applies.
  revUrlFrozenUnlockedFallsThrough = expectEq "github:o/r/bbbb" (
    helpers._cacheRevUrl {
      name = "x";
      unpins.x = "bbbb";
      frozen = true;
      baseUrl = "github:o/r";
      cacheRev = "cccc";
      fallback = null;
    }
  );

  # An unpin on an input the cache no longer pins pins nothing: the orchestrator
  # prunes it, and Nix would otherwise bake a rev nothing checks.
  revUrlUnpinIgnoredWhenNotPinned = expectEq "github:o/r/aaaa" (
    helpers._cacheRevUrl {
      name = "x";
      unpins.x = {
        rev = "bbbb";
        lastModified = 10;
      };
      frozen = false;
      baseUrl = "github:o/r";
      lockRev = "/aaaa";
      fallback = "github:o/r/main";
    }
  );

  # Unpatched leaves pass no lock rev and a null fallback: untracked keeps the declaration.
  revUrlUnpatchedUntracked = expectEq null (
    helpers._cacheRevUrl {
      name = "x";
      unpins = { };
      frozen = false;
      baseUrl = "github:o/r";
      fallback = null;
    }
  );

  revUrlUnpatchedCachePin = expectEq "github:o/r/cccc" (
    helpers._cacheRevUrl {
      name = "x";
      unpins = { };
      frozen = false;
      baseUrl = "github:o/r";
      cacheRev = "cccc";
      fallback = null;
    }
  );

  # --- _unpinLatestUrl (cache-unpin "latest", inputs.nix) -----------------
  unpinLatestUrlNoRef = expectEq "github:o/r" (helpers._unpinLatestUrl "github:o/r");

  # An author branch is what "latest" means for that input, so it survives.
  unpinLatestUrlBranchRef = expectEq "github:o/r/main" (helpers._unpinLatestUrl "github:o/r/main");

  # A commit hash is not a branch: only the default branch is left to ask.
  unpinLatestUrlRevRef = expectEq "github:o/r" (
    helpers._unpinLatestUrl "github:o/r/0123456789abcdef0123456789abcdef01234567"
  );

  unpinLatestUrlQueryKept = expectEq "github:o/r?dir=sub" (
    helpers._unpinLatestUrl "github:o/r?dir=sub"
  );

  unpinLatestUrlBranchAndQuery = expectEq "github:o/r/main?dir=sub" (
    helpers._unpinLatestUrl "github:o/r/main?dir=sub"
  );

  # `?rev=` pins exactly like the path form, so an unpin must drop it; other
  # query parameters survive in order.
  unpinLatestUrlRevQuery = expectEq "github:o/r" (
    helpers._unpinLatestUrl "github:o/r?rev=0123456789abcdef0123456789abcdef01234567"
  );

  unpinLatestUrlRefAndRevQuery = expectEq "github:o/r?ref=main" (
    helpers._unpinLatestUrl "github:o/r?ref=main&rev=0123456789abcdef0123456789abcdef01234567"
  );

  unpinLatestUrlBranchAndRevQuery = expectEq "github:o/r/main" (
    helpers._unpinLatestUrl "github:o/r/main?rev=0123456789abcdef0123456789abcdef01234567"
  );

  unpinLatestUrlDirAndRevQuery = expectEq "github:o/r?dir=sub" (
    helpers._unpinLatestUrl "github:o/r?dir=sub&rev=0123456789abcdef0123456789abcdef01234567"
  );

  # A `?` left with no parameters is dropped, not left trailing.
  unpinLatestUrlEmptyQuery = expectEq "github:o/r" (helpers._unpinLatestUrl "github:o/r?");

  # --- _leafFrozen (--update-except leaf spelling, inputs.nix) ------------
  leafFrozenByPlainName = expectOk (
    helpers._leafFrozen {
      name = "sub/foo";
      frozen = [ "sub/foo" ];
    }
  );

  # A patched input's upstream node is `<input>_source`, which --update-except
  # lists in the state lock, so that spelling has to freeze it too.
  leafFrozenBySourceName = expectOk (
    helpers._leafFrozen {
      name = "sub/foo";
      frozen = [ "sub/foo_source" ];
    }
  );

  leafFrozenIgnoresUnrelated = expectOk (
    !(helpers._leafFrozen {
      name = "sub/foo";
      frozen = [
        "sub/bar"
        "sub/bar_source"
        "foo"
      ];
    })
  );

  # --- _lockRootLastModified (inputs.nix) --------------------------------
  lockRootLastModifiedPresent = expectEq 1234 (
    helpers._lockRootLastModified {
      name = "nixpkgs";
      lock = {
        nodes = {
          root.inputs.nixpkgs = "nixpkgs-node";
          nixpkgs-node.locked.lastModified = 1234;
        };
      };
    }
  );

  # The cache's own CI publishes a synthetic channel lock with revs only.
  lockRootLastModifiedAbsent = expectEq null (
    helpers._lockRootLastModified {
      name = "nixpkgs";
      lock = {
        nodes = {
          root.inputs.nixpkgs = "nixpkgs-node";
          nixpkgs-node.locked.rev = "aaaa";
        };
      };
    }
  );

  lockRootLastModifiedMissingNode = expectEq null (
    helpers._lockRootLastModified {
      name = "nixpkgs";
      lock.nodes.root.inputs = { };
    }
  );

  # --- _cacheRevEntry (tracked-inputs.json, inputs.nix) -------------------
  cacheRevEntryCarriesTimestamp =
    expectEq
      {
        rev = "aaaa";
        repo = "github:o/r";
        lastModified = 99;
      }
      (
        helpers._cacheRevEntry {
          name = "jovian";
          url = "github:o/r";
          revs.jovian = {
            rev = "aaaa";
            repo = "github:o/r";
            lastModified = 99;
          };
        }
      );

  cacheRevEntryBareString =
    expectEq
      {
        rev = "aaaa";
        repo = "";
        lastModified = null;
      }
      (
        helpers._cacheRevEntry {
          name = "jovian";
          url = "github:o/r";
          revs.jovian = "aaaa";
        }
      );

  # The nixpkgs chain, with an unpin between the freeze and the cache pin.
  genflakeNixpkgsUrlUnpinnedChain =
    let
      nixpkgsFrozenRev = "";
      nixpkgsUnpinRev = "cccc";
      nixpkgsCacheRev = "bbbb";
      nixpkgsChannel = "github:nixos/nixpkgs/nixos-unstable";
      defaultNixpkgsChannel = "github:nixos/nixpkgs/nixos-unstable";
    in
    expectEq "github:nixos/nixpkgs/cccc" (
      if nixpkgsFrozenRev != "" && nixpkgsChannel == defaultNixpkgsChannel then
        "github:nixos/nixpkgs/${nixpkgsFrozenRev}"
      else if nixpkgsUnpinRev != "" && nixpkgsCacheRev != "" then
        "github:nixos/nixpkgs/${nixpkgsUnpinRev}"
      else if nixpkgsCacheRev != "" then
        "github:nixos/nixpkgs/${nixpkgsCacheRev}"
      else
        nixpkgsChannel
    );

  # --- _repoSelected (--update-repos-select matching, inputs.nix) ------
  repoSelectByUrl = expectOk (helpers._repoSelected [ "github:icedos/apps" ] repoSelectAppsName);

  repoSelectByUrlWithRef = expectOk (
    helpers._repoSelected [ "github:icedos/apps/main" ] repoSelectAppsName
  );

  repoSelectByInputName = expectOk (helpers._repoSelected [ repoSelectAppsName ] repoSelectAppsName);

  repoSelectMiss = expectOk (!(helpers._repoSelected [ "github:other/repo" ] repoSelectAppsName));

  # --- repoFetchOptional / repoFetchDeps (icedos.nix) --------------------

  # One repo listed by several config files: the non-default flag wins wherever
  # it sits in the list, so the result cannot depend on config file name order.
  repoFlagsOptionalLastEntry =
    expectEq
      {
        "github:icedos/apps" = true;
      }
      (mkRepoFlags [
        { url = "github:icedos/apps"; }
        {
          url = "github:icedos/apps";
          fetchOptionalDependencies = true;
        }
      ]).optional;

  repoFlagsOptionalFirstEntry =
    expectEq
      {
        "github:icedos/apps" = true;
      }
      (mkRepoFlags [
        {
          url = "github:icedos/apps";
          fetchOptionalDependencies = true;
        }
        { url = "github:icedos/apps"; }
      ]).optional;

  repoFlagsOptionalUnsetStaysOff =
    expectEq
      {
        "github:icedos/apps" = false;
      }
      (mkRepoFlags [
        { url = "github:icedos/apps"; }
        { url = "github:icedos/apps"; }
      ]).optional;

  repoFlagsDepsLastEntryOptsOut =
    expectEq
      {
        "github:icedos/apps" = false;
      }
      (mkRepoFlags [
        { url = "github:icedos/apps"; }
        {
          url = "github:icedos/apps";
          fetchDependencies = false;
        }
      ]).deps;

  repoFlagsDepsFirstEntryOptsOut =
    expectEq
      {
        "github:icedos/apps" = false;
      }
      (mkRepoFlags [
        {
          url = "github:icedos/apps";
          fetchDependencies = false;
        }
        { url = "github:icedos/apps"; }
      ]).deps;

  repoFlagsPerRepo =
    expectEq
      {
        "github:icedos/apps" = false;
        "github:icedos/kde" = true;
      }
      (mkRepoFlags [
        { url = "github:icedos/apps"; }
        {
          url = "github:icedos/kde";
          fetchOptionalDependencies = true;
        }
      ]).optional;

  # --- hasModule (scan.nix) ---------------------------------------------

  hasModuleNamePresent = expectOk (hasModule {
    config = fakeConfig loaded;
    name = "steam";
  });
  hasModuleNameAbsent = expectOk (
    !(hasModule {
      config = fakeConfig loaded;
      name = "ghost";
    })
  );
  hasModuleUrlMatch = expectOk (hasModule {
    config = fakeConfig loaded;
    url = "github:icedos/apps";
    name = "btop";
  });
  # url branch: name not in that repo -> false (it is in another repo)
  hasModuleUrlWrongRepo = expectOk (
    !(hasModule {
      config = fakeConfig loaded;
      url = "github:icedos/desktop";
      name = "steam";
    })
  );
  hasModuleUrlNoSuchRepo = expectOk (
    !(hasModule {
      config = fakeConfig loaded;
      url = "github:icedos/ghost";
      name = "btop";
    })
  );
  hasModuleRepoUrlMatch = expectOk (hasModule {
    config = fakeConfig loaded;
    repoUrl = "github:icedos/desktop";
    modules = [ "default" ];
  });
  hasModuleModulesAll = expectOk (hasModule {
    config = fakeConfig loaded;
    modules = [
      "btop"
      "steam"
    ];
  });
  hasModuleModulesPartial = expectOk (
    !(hasModule {
      config = fakeConfig loaded;
      modules = [
        "btop"
        "ghost"
      ];
    })
  );
  # empty loadedModules + valid call -> false, not an abort (the vacuous-truth hole)
  hasModuleEmptyLoadedValid = expectOk (
    !(hasModule {
      config = fakeConfig { };
      name = "btop";
    })
  );
  # empty modules list -> abort (vacuous-truth guard)
  hasModuleEmptyModulesAbort = expectThrow (hasModule {
    config = fakeConfig loaded;
    modules = [ ];
  });
  hasModuleNeitherAbort = expectThrow (hasModule {
    config = fakeConfig loaded;
  });
  # empty loadedModules + malformed call -> still aborts (seq forces the guard)
  hasModuleEmptyLoadedMalformed = expectThrow (hasModule {
    config = fakeConfig { };
  });

  # --- desktopSessionTargets (scan.nix) --------------------------------

  # No DE repo loaded -> no targets (graphical-session.target covers it).
  desktopSessionTargetsNone = expectOk (desktopSessionTargets (fakeConfig { }) == [ ]);
  # desktop#default is not a DE repo -> still nothing.
  desktopSessionTargetsDesktopOnly = expectOk (desktopSessionTargets (fakeConfig loaded) == [ ]);
  # kde#default -> plasma target.
  desktopSessionTargetsKde = expectOk (
    desktopSessionTargets (fakeConfig {
      "github:icedos/kde" = [ "default" ];
    }) == [ "plasma-workspace-wayland.target" ]
  );
  # Order is fixed (cosmic, gnome, hyprland, kde), whatever the load order.
  desktopSessionTargetsMulti = expectOk (
    desktopSessionTargets (fakeConfig {
      "github:icedos/kde" = [ "default" ];
      "github:icedos/gnome" = [ "default" ];
      "github:icedos/cosmic" = [ "default" ];
    }) == [
      "cosmic-session.target"
      "gnome-session.target"
      "plasma-workspace-wayland.target"
    ]
  );
  # A DE repo without its `default` module loaded does not count.
  desktopSessionTargetsNonDefault = expectOk (
    desktopSessionTargets (fakeConfig {
      "github:icedos/kde" = [ "panel" ];
    }) == [ ]
  );

  mergeHappy = expectOk (
    (merge [
      (mod "github:icedos/a" "m1" { alpha = 1; })
      (mod "github:icedos/b" "m2" { beta = 2; })
    ]).beta == 2
  );
  mergeCollidesBase = expectThrowMatch (merge [
    (mod "github:icedos/a" "m1" { foo = "shadow"; })
  ]) "Duplicate icedosLib name 'foo'";
  mergeCollidesAcross = expectThrowMatch (merge [
    (mod "github:icedos/a" "m1" { bar = 1; })
    (mod "github:icedos/b" "m2" { bar = 2; })
  ]) "Duplicate icedosLib name 'bar'";
  # a non-attrset `lib` field -> friendly throw (never `attrNames` on a string)
  mergeNotAttrs = expectThrowMatch (merge [
    (mod "github:icedos/a" "m1" "not-an-attrset")
  ]) "must be an attrset";

  # --- _opaqueOrKey (icedos.nix) ------------------------------------------
  # A function is opaque (closures cannot be compared) — never a dedup key.
  opaqueFn = expectEq null (opaqueOrKey (x: x));
  # Scalars key as tagged `kind` values (so 42 ≠ 42.0, "abc" ≠ a path, …).
  opaqueString = expectEq {
    kind = "str";
    value = "abc";
  } (opaqueOrKey "abc");
  opaqueInt = expectEq {
    kind = "int";
    value = 42;
  } (opaqueOrKey 42);
  opaqueBool = expectEq {
    kind = "bool";
    value = true;
  } (opaqueOrKey true);
  opaqueFloat = expectEq {
    kind = "float";
    value = 1.5;
  } (opaqueOrKey 1.5);
  # A path keys to a `path`-tagged store string (two refs to the same file
  # dedup, and a path never collides with an equal-looking plain string).
  opaquePath = expectEq {
    kind = "path";
    value = toString ./fixtures/tests-fixture-module.nix;
  } (opaqueOrKey ./fixtures/tests-fixture-module.nix);
  # `null` keys as its own kind (a module value carrying `null` can dedup).
  opaqueNull = expectEq { kind = "null"; } (opaqueOrKey null);
  # Keying inspects `type` alone and never forces a derivation (cyclic attrset;
  # forcing `drvPath` could instantiate).
  opaqueDerivation = expectEq null (opaqueOrKey {
    type = "derivation";
    name = "fake";
    drvPath = "/nix/store/00000000000000000000000000000000-fake.drv";
    out = { };
  });
  # A derivation inside a larger value makes the whole value opaque.
  opaqueDerivationInValue = expectEq null (opaqueOrKey {
    p = fakeDrv;
  });
  # `_type` wrappers are opaque: keying must not descend into branches the module
  # system may drop. `abort` is not caught by tryEval, so only the guard saves this.
  opaquePropertyWrapper = expectEq null (opaqueOrKey (lib.mkIf false (abort "unforced")));
  # Option declarations are `_type`-tagged, so duplicates still fail loudly
  # instead of being silently merged.
  opaqueOptionDecl = expectEq null (opaqueOrKey {
    options.x = lib.mkOption { type = lib.types.str; };
  });
  # A self-referential (cyclic) value degrades to opaque, not `max-call-depth`.
  opaqueCycle = expectEq null (
    opaqueOrKey (
      let
        self = { inherit self; };
      in
      self
    )
  );
  # A value that throws when forced degrades to opaque (never-fetch = opaque).
  opaqueThrows = expectEq null (opaqueOrKey (throw "broken"));
  # Depth-cap boundary on an acyclic value: a 50-deep nest is still keyed, a
  # 51-deep nest exceeds `maxDepth = 50` and degrades to opaque.
  opaqueDepthCap = expectOk (
    opaqueOrKey (builtins.foldl' (acc: _: [ acc ]) 0 (builtins.genList (x: x) 50)) != null
    && opaqueOrKey (builtins.foldl' (acc: _: [ acc ]) 0 (builtins.genList (x: x) 51)) == null
  );
  opaqueList =
    expectEq
      {
        kind = "list";
        keys = [
          {
            kind = "int";
            value = 1;
          }
          {
            kind = "str";
            value = "a";
          }
          {
            kind = "bool";
            value = true;
          }
        ];
      }
      (opaqueOrKey [
        1
        "a"
        true
      ]);
  # Attrsets recurse per attribute (sorted — `==` on the result is stable).
  opaqueAttrs =
    expectEq
      {
        kind = "attrs";
        keys = [
          {
            name = "a";
            key = {
              kind = "int";
              value = 1;
            };
          }
          {
            name = "b";
            key = {
              kind = "str";
              value = "x";
            };
          }
        ];
      }
      (opaqueOrKey {
        a = 1;
        b = "x";
      });
  opaqueNested =
    expectEq
      {
        kind = "attrs";
        keys = [
          {
            name = "a";
            key = {
              kind = "list";
              keys = [
                {
                  kind = "attrs";
                  keys = [
                    {
                      name = "b";
                      key = {
                        kind = "str";
                        value = "y";
                      };
                    }
                  ];
                }
              ];
            };
          }
        ];
      }
      (opaqueOrKey {
        a = [ { b = "y"; } ];
      });
  # Opaque-ness bubbles up: any function anywhere makes the whole key null.
  opaqueFnInList = expectEq null (opaqueOrKey [
    1
    (x: x)
  ]);
  opaqueFnInAttrs = expectEq null (opaqueOrKey {
    config = { ... }: { };
  });
  # The `kind` tag keeps different shapes apart: `{ }` vs `[ ]`, a path vs its
  # store string, `42` vs `42.0` (Nix treats int == float as equal).
  opaqueKindListVsAttrs = expectOk (opaqueOrKey [ ] != opaqueOrKey { });
  opaqueKindPathVsString = expectOk (
    opaqueOrKey ./fixtures/tests-fixture-module.nix
    != opaqueOrKey (toString ./fixtures/tests-fixture-module.nix)
  );
  opaqueKindIntVsFloat = expectOk (opaqueOrKey 42 != opaqueOrKey 42.0);
  # Two structurally-identical (differently-ordered) values get equal keys.
  opaqueEqOrder = expectOk (
    opaqueOrKey {
      a = 1;
      b = {
        c = "x";
      };
    } == opaqueOrKey {
      b = {
        c = "x";
      };
      a = 1;
    }
  );

  # --- _dedupeNixosModules (icedos.nix) ------------------------------------

  # Two shims wrapping the same function-free value dedup to the first (its
  # `_file` survives for provenance).
  dedupeKeepsFirst =
    expectEq
      [
        (lib.setDefaultModuleLocation "locA" shared)
      ]
      (dedupe [
        (lib.setDefaultModuleLocation "locA" shared)
        (lib.setDefaultModuleLocation "locB" shared)
      ]);
  dedupeFirstFile = expectOk (
    (builtins.head (dedupe [
      (lib.setDefaultModuleLocation "locA" shared)
      (lib.setDefaultModuleLocation "locB" shared)
    ]))._file == "locA"
  );
  # A bare value and its shim-wrapped twin still dedup (unwrap happens first).
  dedupeBareAndShim = expectEq [ shared ] (dedupe [
    shared
    (lib.setDefaultModuleLocation "loc" shared)
  ]);
  dedupeDistinct = expectEq 2 (
    builtins.length (dedupe [
      (lib.setDefaultModuleLocation "l1" { config.entries = [ "A" ]; })
      (lib.setDefaultModuleLocation "l2" { config.entries = [ "B" ]; })
    ])
  );
  # Functions are opaque — even syntactically-identical ones are never merged.
  dedupeFnsKept = expectEq 2 (
    builtins.length (dedupe [
      (lib.setDefaultModuleLocation "l1" (_: {
        config.entries = [ "F" ];
      }))
      (lib.setDefaultModuleLocation "l2" (_: {
        config.entries = [ "F" ];
      }))
    ])
  );
  # A shim-wrapped path (the jovian shape) dedups to one.
  dedupePath =
    expectEq
      [
        (lib.setDefaultModuleLocation "locA" ./fixtures/tests-fixture-module.nix)
      ]
      (dedupe [
        (lib.setDefaultModuleLocation "locA" ./fixtures/tests-fixture-module.nix)
        (lib.setDefaultModuleLocation "locB" ./fixtures/tests-fixture-module.nix)
      ]);
  # Dedup preserves the relative order of kept modules (order affects
  # merge/priority precedence), each distinct value kept once.
  dedupeOrder = expectEq [ "l1" "l2" "l3" ] (
    map (m: m._file) (dedupe [
      (lib.setDefaultModuleLocation "l1" { config.entries = [ "A" ]; })
      (lib.setDefaultModuleLocation "l2" { config.entries = [ "B" ]; })
      (lib.setDefaultModuleLocation "l3" { config.entries = [ "C" ]; })
    ])
  );
  # Order is also preserved when a duplicate is dropped in the middle: the
  # kept (first) occurrence's position wins, later ones are skipped in place.
  dedupeDropKeepsOrder = expectEq [ "l1" "l3" ] (
    map (m: m._file) (dedupe [
      (lib.setDefaultModuleLocation "l1" { config.entries = [ "A" ]; })
      (lib.setDefaultModuleLocation "l2" { config.entries = [ "A" ]; })
      (lib.setDefaultModuleLocation "l3" { config.entries = [ "B" ]; })
    ])
  );

  # --- end-to-end: identical module values through evalModules -------------
  # Raw emission loads the identical value twice (the gap this closes).
  e2eRawDouble = expectEq [ "S" "S" ] (e2eEntries [
    (lib.setDefaultModuleLocation "locA" shared)
    (lib.setDefaultModuleLocation "locB" shared)
  ]);
  e2eDeduped = expectEq [ "S" ] (
    e2eEntries (dedupe [
      (lib.setDefaultModuleLocation "locA" shared)
      (lib.setDefaultModuleLocation "locB" shared)
    ])
  );
  # Distinct values both survive dedup (nixpkgs merge order is unspecified,
  # so compare as a set).
  e2eDistinct = expectOk (
    let
      result = e2eEntries (dedupe [
        (lib.setDefaultModuleLocation "l1" { config.entries = [ "A" ]; })
        (lib.setDefaultModuleLocation "l2" { config.entries = [ "B" ]; })
      ]);
    in
    builtins.length result == 2 && builtins.elem "A" result && builtins.elem "B" result
  );
  # Function module values are never merged, even when identical.
  e2eFns = expectEq [ "F" "F" ] (
    e2eEntries (dedupe [
      (lib.setDefaultModuleLocation "l1" (_: {
        config.entries = [ "F" ];
      }))
      (lib.setDefaultModuleLocation "l2" (_: {
        config.entries = [ "F" ];
      }))
    ])
  );
  # Shim-wrapped identical paths (the jovian case) dedup to one.
  e2ePath = expectEq [ "S" ] (
    e2eEntries (dedupe [
      (lib.setDefaultModuleLocation "locA" ./fixtures/tests-fixture-module.nix)
      (lib.setDefaultModuleLocation "locB" ./fixtures/tests-fixture-module.nix)
    ])
  );

  # ── cross-source: repo (external) + config-root (extra) modules ────────────
  # Mirrors `modulesFromConfig.nixosModules`: each source dedups, then the combine does.
  crossSourceDedup =
    let
      emit =
        url: name:
        (mod url name null)
        // {
          outputs.nixosModules = _: [ shared ];
        };
      extract = src: fullIcedos.getExternalModuleOutputs src;
    in
    expectEq [ "S" ] (
      e2eEntries (
        dedupe (
          (extract [ (emit "path:src" "dup-a") ]).nixosModules { inputs = { }; }
          ++ (extract [ (emit "config" "duptest-extra") ]).nixosModules { inputs = { }; }
        )
      )
    );

  # Two config-root extra modules emitting the same value, flattened as one
  # source (the `extraModulesP2` list), load it once.
  extraOnlyDedup =
    let
      emit =
        name:
        (mod "config" name null)
        // {
          outputs.nixosModules = _: [ shared ];
        };
    in
    expectEq [ "S" ] (
      e2eEntries (
        (fullIcedos.getExternalModuleOutputs [
          (emit "x-a")
          (emit "x-b")
        ]).nixosModules
          { inputs = { }; }
      )
    );

  crossSourceDistinct = expectOk (
    let
      emit =
        url: name: value:
        (mod url name null)
        // {
          outputs.nixosModules = _: [ value ];
        };
      extract = src: fullIcedos.getExternalModuleOutputs src;
      result = e2eEntries (
        dedupe (
          (extract [ (emit "path:src" "dup-a" { config.entries = [ "A" ]; }) ]).nixosModules { inputs = { }; }
          ++ (extract [ (emit "config" "duptest-extra" { config.entries = [ "B" ]; }) ]).nixosModules {
            inputs = { };
          }
        )
      );
    in
    builtins.length result == 2 && builtins.elem "A" result && builtins.elem "B" result
  );

  # ── icedos.system.extra-flakes ─────────────────────────────────────────────
  # Driven on `mkIcedos` directly; `modulesFromConfig` would need a config root.

  # Flake-input emission: `{ url; inputs; }` value (modulesToLoad stripped),
  # so `inputs.<x>.follows` passthrough survives into the generated flake.
  efInputs = expectEq [
    {
      name = "jovian";
      value = {
        url = "github:jovian-experiments/jovian-nixos";
        inputs = {
          nixpkgs = {
            follows = "nixpkgs";
          };
        };
      };
    }
  ] ((mkIcedos { }).extraFlakeInputs (efIcedos.extraFlakes));
  efInputsBare =
    expectEq
      [
        {
          name = "x";
          value = {
            url = "y";
          };
        }
      ]
      (
        (mkIcedos { }).extraFlakeInputs [
          {
            name = "x";
            url = "y";
          }
        ]
      );
  # Masked-input entries carry the bare name in both fields (the
  # `_createMaskedInputs` contract).
  efMasked = expectEq [
    {
      _originalName = "jovian";
      name = "jovian";
    }
  ] ((mkIcedos { }).extraFlakeMaskedInputs efIcedos.extraFlakes);
  efValid = expectOk ((mkIcedos { })._validateExtraFlakes [ ]);
  efValidEntry = expectOk ((mkIcedos { })._validateExtraFlakes efIcedos.extraFlakes);
  # Validation rejects: reserved name, duplicate names, bad name regex, empty
  # url, unknown key, empty modulesToLoad path.
  efReserved = expectThrow (
    (mkIcedos { })._validateExtraFlakes [
      {
        name = "nixpkgs";
        url = "x";
      }
    ]
  );
  efDuplicate = expectThrow (
    (mkIcedos { })._validateExtraFlakes [
      {
        name = "a";
        url = "x";
      }
      {
        name = "a";
        url = "y";
      }
    ]
  );
  efBadRegex = expectThrow (
    (mkIcedos { })._validateExtraFlakes [
      {
        name = "1bad";
        url = "x";
      }
    ]
  );
  efEmptyUrl = expectThrow (
    (mkIcedos { })._validateExtraFlakes [
      {
        name = "ok";
        url = "";
      }
    ]
  );
  efUnknownKey = expectThrow (
    (mkIcedos { })._validateExtraFlakes [
      {
        name = "ok";
        url = "x";
        bogus = 1;
      }
    ]
  );
  efEmptyPath = expectThrow (
    (mkIcedos { })._validateExtraFlakes [
      {
        name = "ok";
        url = "x";
        modulesToLoad = [ "" ];
      }
    ]
  );

  # modulesToLoad selection: dotted-path walk, single provenance shim.
  efLoad =
    expectEq
      [
        (lib.setDefaultModuleLocation "icedos.system.extra-flakes[0].modulesToLoad[0]" shared)
      ]
      (
        efIcedos.extraFlakeModules {
          inputs = {
            jovian = {
              nixosModules = {
                default = shared;
              };
            };
          };
        }
      );
  efLoadMulti =
    expectEq
      [
        (lib.setDefaultModuleLocation "icedos.system.extra-flakes[0].modulesToLoad[0]" {
          config.entries = [ "A" ];
        })
        (lib.setDefaultModuleLocation "icedos.system.extra-flakes[0].modulesToLoad[1]" {
          config.entries = [ "B" ];
        })
        (lib.setDefaultModuleLocation "icedos.system.extra-flakes[1].modulesToLoad[0]" {
          config.entries = [ "C" ];
        })
      ]
      (
        (mkIcedos {
          system.extra-flakes = [
            {
              name = "a";
              url = "u";
              modulesToLoad = [
                "out.a"
                "out.b"
              ];
            }
            {
              name = "b";
              url = "v";
              modulesToLoad = [ "out.c" ];
            }
          ];
        }).extraFlakeModules
          {
            inputs = {
              a = {
                out = {
                  a = {
                    config.entries = [ "A" ];
                  };
                  b = {
                    config.entries = [ "B" ];
                  };
                };
              };
              b = {
                out = {
                  c = {
                    config.entries = [ "C" ];
                  };
                };
              };
            };
          }
      );
  # Selections are lazy inside the provenance shim, so `deepSeq` lands the throw
  # inside `expectThrow`'s tryEval.
  efMissingInput = expectThrow (
    builtins.deepSeq (efIcedos.extraFlakeModules {
      inputs = { };
    }) true
  );
  efMissingSegment = expectThrow (
    builtins.deepSeq (efIcedos.extraFlakeModules {
      inputs = {
        jovian = { };
      };
    }) true
  );
  efNullOutput = expectThrow (
    builtins.deepSeq (efIcedos.extraFlakeModules {
      inputs = {
        jovian = {
          nixosModules = {
            default = null;
          };
        };
      };
    }) true
  );

  # A module referencing `inputs.jovian` resolves against the registered extra
  # flake; forcing it runs `_extractNixosModules`' validation and guards.
  efMaskedExposure = expectEq [ "S" ] (
    e2eEntries (
      (efBare.getExternalModuleOutputs [
        (
          (mod "path:src" "uses-jovian" null)
          // {
            outputs.nixosModules = { inputs, ... }: [ { imports = [ inputs.jovian.nixosModules.default ]; } ];
          }
        )
      ]).nixosModules
        {
          inputs = {
            jovian = {
              nixosModules = {
                default = shared;
              };
            };
          };
        }
    )
  );

  # A module input whose bare name matches an extraFlake aborts; `deepSeq` lands
  # the lazily-emitted throw inside tryEval.
  efCollision = expectThrow (
    builtins.deepSeq (
      (efBare.getExternalModuleOutputs [
        (
          (mod "path:src" "collide" null)
          // {
            inputs = {
              jovian = {
                url = "v";
              };
            };
            outputs.nixosModules = { inputs, ... }: [
              { imports = [ (inputs.jovian.nixosModules or { }).default ]; }
            ];
          }
        )
      ]).nixosModules
        {
          inputs = { };
        }
    ) true
  );

  # `_extraFlakeNameCollisions` backs both the masked-input and repo-input
  # guards, so driving it directly covers the latter too.
  efNameCollisionsHelper = expectEq [ "jovian" ] (
    (mkIcedos {
      system.extra-flakes = [
        {
          name = "jovian";
          url = "path:/dev/null";
        }
      ];
    })._extraFlakeNameCollisions
      [
        "nur"
        "jovian"
        "home-manager"
      ]
  );

  # An extraFlake named exactly like a module's generated input name would
  # otherwise silently overwrite it in `listToAttrs`.
  efCollisionNamespaced =
    let
      collisionIcedos = mkIcedos {
        system.extra-flakes = [
          {
            name = helpers.moduleInputName {
              repo = "path:src";
              module = "cmod";
              input = "jovian";
            };
            url = "path:/dev/null";
          }
        ];
      };
    in
    expectThrow (
      builtins.deepSeq (
        (collisionIcedos.getExternalModuleOutputs [
          (
            (mod "path:src" "cmod" null)
            // {
              inputs = {
                jovian = {
                  url = "v";
                };
              };
              outputs.nixosModules = { inputs, ... }: [
                { imports = [ (inputs.jovian.nixosModules or { }).default ]; }
              ];
            }
          )
        ]).nixosModules
          {
            inputs = { };
          }
      ) true
    );

  # One value emitted by a module and by a `modulesToLoad` selection loads once.
  efCrossSourceDedup = expectEq [ "S" ] (
    e2eEntries (
      dedupe (
        (efIcedos.getExternalModuleOutputs [
          (
            (mod "path:src" "dup-a" null)
            // {
              outputs.nixosModules = _: [ shared ];
            }
          )
        ]).nixosModules
          {
            inputs = { };
          }
        ++ efIcedos.extraFlakeModules {
          inputs = {
            jovian = {
              nixosModules = {
                default = shared;
              };
            };
          };
        }
      )
    )
  );

  efMapperPackages = expectEq [ efMapperDrvApp ] (
    efMapperIcedos.pkgs.mapper efMapperPkgs [
      "icedosExtraFlakes.extraApp.app"
    ]
  );

  efMapperLegacyPackages = expectEq [ efMapperDrvLegacyOnly ] (
    efMapperIcedos.pkgs.mapper efMapperPkgs [
      "icedosExtraFlakes.extraApp.legacyOnly"
    ]
  );

  efMapperPrecedence = expectEq [ efMapperDrvOverlap ] (
    efMapperIcedos.pkgs.mapper efMapperPkgs [
      "icedosExtraFlakes.extraApp.overlap"
    ]
  );

  efMapperRegular = expectEq [ "drv-btop" ] (
    efMapperIcedos.pkgs.mapper efMapperPkgs [
      "btop"
    ]
  );

  efMapperRegularDotted = expectEq [ "drv-kate" ] (
    efMapperIcedos.pkgs.mapper efMapperPkgs [
      "kdePackages.kate"
    ]
  );

  efMapperSetWithPkgsAttr = expectEq [ "pkg-requests" ] (
    efMapperIcedos.pkgs.mapper efMapperPkgsWithPkgsAttr [
      "requests"
    ]
  );

  efMapperUnconfiguredFlake = expectThrow (
    builtins.deepSeq (efMapperIcedos.pkgs.mapper efMapperPkgs [
      "icedosExtraFlakes.nixpkgs.hello"
    ]) true
  );

  efMapperBarePrefix = expectThrow (
    builtins.deepSeq (efMapperIcedos.pkgs.mapper efMapperPkgs [
      "icedosExtraFlakes"
    ]) true
  );

  efMapperAttrSetNotPackage = expectThrow (
    builtins.deepSeq (efMapperIcedos.pkgs.mapper efMapperPkgs [
      "icedosExtraFlakes.extraApp.subSet"
    ]) true
  );

  efMapperFunctionNotPackage = expectThrow (
    builtins.deepSeq (efMapperIcedos.pkgs.mapper efMapperPkgs [
      "icedosExtraFlakes.extraApp.fnPkg"
    ]) true
  );

  efMapperStringNotPackage = expectThrow (
    builtins.deepSeq (efMapperIcedos.pkgs.mapper efMapperPkgs [
      "icedosExtraFlakes.extraApp.strPkg"
    ]) true
  );

  efMapperNullPackage = expectThrow (
    builtins.deepSeq (efMapperIcedos.pkgs.mapper efMapperPkgs [
      "icedosExtraFlakes.extraApp.nullPkg"
    ]) true
  );

  efMapperMissingInput = expectThrow (
    builtins.deepSeq (
      let
        libMissingInput = import ../lib/default.nix {
          inherit lib;
          config = {
            system.extra-flakes = [ { name = "nonExistent"; } ];
          };
          inputs = efMapperInputs;
          pkgs = { };
          enableLogging = false;
          self = "tests";
        };
      in
      libMissingInput.pkgs.mapper efMapperPkgs [
        "icedosExtraFlakes.nonExistent.app"
      ]
    ) true
  );

  efMapperMissingSystem = expectThrowMatch (builtins.deepSeq (efMapperIcedos.pkgs.mapper efMapperPkgs
    [
      "icedosExtraFlakes.armOnly.app"
    ]
  ) true) "requested architecture 'x86_64-linux' is missing from flake input 'armOnly'";

  efMapperMissingPackage = expectThrow (
    builtins.deepSeq (efMapperIcedos.pkgs.mapper efMapperPkgs [
      "icedosExtraFlakes.extraApp.doesNotExist"
    ]) true
  );

  efMapperLegacyOnlyTypoBlamesPackage = expectThrowMatch (builtins.deepSeq (efMapperIcedos.pkgs.mapper
    efMapperPkgs
    [
      "icedosExtraFlakes.legacyOnly.helo"
    ]
  ) true) "not found";

  efMapperMissingPackageName = expectThrowMatch (builtins.deepSeq (efMapperIcedos.pkgs.mapper
    efMapperPkgs
    [
      "icedosExtraFlakes.extraApp"
    ]
  ) true) "missing package name";

  efMapperNonDerivationInPackagesFallbacksToLegacy =
    expectEq
      [
        efMapperDrvLegacyOnly
        efMapperDrvLegacyOnly
      ]
      (
        efMapperIcedos.pkgs.mapper efMapperPkgs [
          "icedosExtraFlakes.extraApp.maskedByNull"
          "icedosExtraFlakes.extraApp.maskedBySet"
        ]
      );

  efMapperSystemFromConfigArch = expectEq [ efMapperDrvApp ] (
    let
      libWithArch = import ../lib/default.nix {
        inherit lib;
        config = {
          system.arch = "x86_64-linux";
          system.extra-flakes = [ { name = "extraApp"; } ];
        };
        inputs = efMapperInputs;
        pkgs = { };
        enableLogging = false;
        self = "tests";
      };
    in
    libWithArch.pkgs.mapper { } [
      "icedosExtraFlakes.extraApp.app"
    ]
  );

  efMapperCannotDetermineSystem = expectThrowMatch (builtins.deepSeq (
    let
      libNoArch = import ../lib/default.nix {
        inherit lib;
        config = {
          system.extra-flakes = [ { name = "extraApp"; } ];
        };
        inputs = efMapperInputs;
        pkgs = { };
        enableLogging = false;
        self = "tests";
      };
    in
    libNoArch.pkgs.mapper { } [
      "icedosExtraFlakes.extraApp.app"
    ]
  ) true) "cannot determine system architecture";

  # --- end-to-end hardening (review regressions) ---------------------------
  # Derivation-bearing values key as opaque and never crash on the cycle.
  opaqueDerivationKeepsOpaque = expectOk (
    let
      a = opaqueOrKey {
        config.entries = [ "S" ];
        p = fakeDrv;
      };
      b = opaqueOrKey {
        config.entries = [ "S" ];
        p = fakeDrv;
      };
    in
    a == null && b == null
  );
  # A value that throws when forced never dedups and never aborts eval; only the
  # `throw` makes these payloads opaque.
  e2eThrowsKeepsBoth = expectEq [ "S" "S" ] (
    e2eEntriesWith
      [
        {
          options.boom = lib.mkOption { type = lib.types.unspecified; };
        }
      ]
      (dedupe [
        (lib.setDefaultModuleLocation "l1" {
          config.entries = [ "S" ];
          config.boom = throw "never";
        })
        (lib.setDefaultModuleLocation "l2" {
          config.entries = [ "S" ];
          config.boom = throw "never";
        })
      ])
  );
  # Without the `path` tag both would key to the same store string and dedup.
  e2ePathVsStringKeepsBoth = expectEq [ "S" "S" ] (
    e2eEntriesWith
      [
        {
          options.src = lib.mkOption { type = lib.types.unspecified; };
        }
      ]
      (dedupe [
        (lib.setDefaultModuleLocation "p" {
          config.entries = [ "S" ];
          config.src = ./fixtures/tests-fixture-module.nix;
        })
        (lib.setDefaultModuleLocation "s" {
          config.entries = [ "S" ];
          config.src = toString ./fixtures/tests-fixture-module.nix;
        })
      ])
  );
  # `{ _file; imports; config; }` is a real module, not a shim: a buggy unwrap
  # would key on its imports alone and drop the body.
  e2eRealModuleKeepsBoth = expectOk (
    let
      result = e2eEntries (dedupe [
        (lib.setDefaultModuleLocation "l1" {
          _file = "inner-1";
          imports = [ { config.entries = [ "I" ]; } ];
          config.entries = [ "S" ];
        })
        (lib.setDefaultModuleLocation "l2" {
          _file = "inner-2";
          imports = [ { config.entries = [ "I" ]; } ];
          config.entries = [ "S" ];
        })
      ]);
    in
    # Both kept (4 entries) — a buggy unwrap would collapse to one module (2).
    builtins.length result == 4 && builtins.elem "S" result && builtins.elem "I" result
  );

  # --- extraOptions (lib/config/extra-options.nix) -----------------------
  # Defaults from the schema materialise without any injected value.
  extraDefault = expectEq 8080 (extraEval [ (extraOptions.declare extraSchema) ]).services.myapp.port;

  # `inject` re-applies user-set values per-path (the build-stage raw passthrough
  # analog at genflake stage).
  extraInjectValue = expectEq 9000 (
    (extraEval (
      [
        (extraOptions.declare extraSchema)
      ]
      ++ (extraOptions.inject extraSchema extraUserConfig)
    )).services.myapp.port
  );

  extraInjectAll = expectOk (
    let
      cfg = extraEval (
        [
          (extraOptions.declare extraSchema)
        ]
        ++ (extraOptions.inject extraSchema extraUserConfig)
      );
    in
    cfg.services.myapp.enable == true
    && cfg.services.myapp.port == 9000
    && cfg.services.myapp.name == "app"
  );

  # A leaf without a schema `default` must not get a synthesised `default = null`,
  # which would fail the type check for every unset typed option.
  extraNoDefaultOmitsDefault = expectOk (
    let
      opt =
        (lib.evalModules {
          modules = [
            (extraOptions.declare {
              x.port = {
                type = "int";
              };
            })
          ];
        }).options.x.port;
    in
    !(opt ? default)
  );

  # No-default leaf + user value (via inject): resolves to the value, not an error.
  extraNoDefaultResolves = expectEq 9000 (
    let
      schema = {
        x.port = {
          type = "int";
        };
      };
    in
    (extraEval ([ (extraOptions.declare schema) ] ++ (extraOptions.inject schema { x.port = 9000; })))
    .x.port
  );

  # A wrong-typed injected value fails EAGERLY at inject time (genflake), not
  # silently until something reads the option: shape check via `leafType.check`.
  extraInjectBadShapeThrows = expectThrowMatch (
    let
      schema = {
        x.plugins = {
          type = "stringList";
        };
      };
    in
    extraEval ([ (extraOptions.declare schema) ] ++ (extraOptions.inject schema { x.plugins = 42; }))
  ) "x.plugins";

  # … and a wrong value for a constrained scalar keeps its rich validator
  # message (constraint violation, not the generic shape fallback).
  extraInjectBadScalarThrows = expectThrowMatch (
    let
      schema = {
        x.port = {
          type = "int";
          min = 1;
          max = 65535;
        };
      };
    in
    extraEval ([ (extraOptions.declare schema) ] ++ (extraOptions.inject schema { x.port = 999999; }))
  ) "x.port";

  # An unset no-default leaf is "was accessed but has no value defined" (a throw), not a silent null.
  extraNoDefaultUnsetThrows = expectThrow (
    (extraEval [
      (extraOptions.declare {
        x.port = {
          type = "int";
        };
      })
    ]).x.port
  );

  # … but unset `list`/`attrs` leaves resolve via nixpkgs' `type.emptyValue`.
  # Needs a 2026-era nixpkgs; older `mergeDefinitions` lacks that branch.
  extraEmptyValueList = expectEq [ ] (
    (extraEval [
      (extraOptions.declare {
        x.vals = {
          type = "stringList";
        };
      })
    ]).x.vals
  );
  extraEmptyValueAttrs = expectEq { } (
    (extraEval [
      (extraOptions.declare {
        x.byName = {
          type = "attrs";
          item = "string";
        };
      })
    ]).x.byName
  );

  # enum leaf: schema default applies, inject overrides it.
  extraEnumEval = expectEq "b" (
    let
      schema = {
        x.mode = {
          type = "enum";
          choices = [
            "a"
            "b"
          ];
          default = "a";
        };
      };
    in
    (extraEval ([ (extraOptions.declare schema) ] ++ (extraOptions.inject schema { x.mode = "b"; })))
    .x.mode
  );

  extraAttrsEval = expectEq { foo = "bar"; } (
    let
      schema = {
        x.byName = {
          type = "attrs";
          item = "string";
        };
      };
    in
    (extraEval (
      [
        (extraOptions.declare schema)
      ]
      ++ (extraOptions.inject schema {
        x.byName = {
          foo = "bar";
        };
      })
    )).x.byName
  );

  extraListDescriptorEval = expectEq [ 1 2 ] (
    let
      schema = {
        x.nums = {
          type = "list";
          item = {
            type = "int";
            min = 1;
          };
        };
      };
    in
    (extraEval (
      [
        (extraOptions.declare schema)
      ]
      ++ (extraOptions.inject schema {
        x.nums = [
          1
          2
        ];
      })
    )).x.nums
  );

  # floatList accepts ints — TOML parses whole numbers as ints, so the list
  # variant must mirror the scalar `float` type (types.number, not types.float).
  extraFloatListAcceptsInts = expectEq [ 1 2 3 ] (
    let
      schema = {
        x.vals = {
          type = "floatList";
          default = [ ];
        };
      };
    in
    (extraEval (
      [
        (extraOptions.declare schema)
      ]
      ++ (extraOptions.inject schema {
        x.vals = [
          1
          2
          3
        ];
      })
    )).x.vals
  );

  # The validate.* checks attached to constrained types fire on bad user values.
  extraValidationFires = expectThrow (
    (extraEval [
      (extraOptions.declare {
        x.y = {
          type = "int";
          min = 0;
          max = 10;
        };
      })
      {
        config.x.y = 99;
      }
    ]).x.y
  );

  # The declaring module is wrapped in the marker, so it lands in the option's
  # `declarations` (this is what genflake's optionsDoc keep-filter matches).
  extraMarkerInDeclarations = expectOk (
    lib.elem extraOptions.marker (
      (lib.evalModules {
        modules = [ (extraOptions.declare extraSchema) ];
      }).options.services.myapp.port.declarations or [ ]
    )
  );

  # icedos.* paths are the per-file `config.icedos` imports' job, not inject's.
  extraInjectSkipsIcedos = expectEq [ ] (
    extraOptions.inject
      {
        icedos.applications.x.enable = {
          type = "bool";
        };
      }
      {
        icedos.applications.x.enable = true;
      }
  );

  # A `record` leaf: field defaults apply under a submodule type.
  extraRecordDefault = expectOk (
    let
      cfg = extraEval [
        (extraOptions.declare {
          services.srv = {
            type = "record";
            fields = {
              host = {
                type = "string";
                default = "localhost";
              };
              port = {
                type = "int";
                default = 8080;
              };
            };
          };
        })
        {
          config.services.srv = {
            host = "0.0.0.0";
          };
        }
      ];
    in
    cfg.services.srv.port == 8080 && cfg.services.srv.host == "0.0.0.0"
  );

  # A constrained `list` item type rejects non-conforming elements (deepSeq
  # forces the lazily-checked elements so the throw lands in tryEval).
  extraListBadItem = expectThrow (
    builtins.deepSeq ((extraEval [
      (extraOptions.declare {
        x.nums = {
          type = "list";
          item = "int";
        };
      })
      {
        config.x.nums = [
          1
          "a"
        ];
      }
    ]).x.nums
    ) true
  );

  # Schema validation aborts loudly at `declare` time.
  extraRootNotTable = expectThrow (extraOptions.declare 5);
  extraRootTyped = expectThrow (extraOptions.declare { type = "bool"; });
  extraUnknownType = expectThrow (
    extraOptions.declare {
      x.y = {
        type = "bogus";
      };
    }
  );
  extraScalarNamespace = expectThrow (extraOptions.declare { x.y = 5; });
  extraUnexpectedKey = expectThrow (
    extraOptions.declare {
      x.y = {
        type = "bool";
        bogus = 1;
      };
    }
  );
  extraEnumNoChoices = expectThrow (
    extraOptions.declare {
      x.y = {
        type = "enum";
      };
    }
  );
  extraEnumBadDefault = expectThrow (
    extraOptions.declare {
      x.y = {
        type = "enum";
        choices = [ "a" ];
        default = "b";
      };
    }
  );
  # A constraint-violating default aborts when the option is evaluated; deepSeq
  # lands the throw in tryEval.
  extraBadStringDefault = expectThrow (
    builtins.deepSeq (extraOptions.declare {
      x.y = {
        type = "string";
        minLength = 5;
        default = "ab";
      };
    }) true
  );

  # Empty schema: declare is a no-op module, inject produces nothing.
  extraEmptyInject = expectEq [ ] (extraOptions.inject { } { });
  extraEmptyDeclare = expectOk (
    (lib.evalModules {
      modules = [ (extraOptions.declare { }) ];
    }).options.services or { } == { }
  );

  # Deep composite validation at inject time (genflake): a bad list element,
  # a bad attrs value, and a bad/undeclared record field all throw eagerly.
  extraListBadElemInject = expectThrow (
    let
      schema = {
        x.nums = {
          type = "list";
          item = "int";
        };
      };
    in
    (extraEval (
      [
        (extraOptions.declare schema)
      ]
      ++ (extraOptions.inject schema {
        x.nums = [
          1
          "two"
        ];
      })
    )).x.nums
  );
  extraAttrsBadValueInject = expectThrow (
    let
      schema = {
        x.byName = {
          type = "attrs";
          item = "int";
        };
      };
    in
    (extraEval (
      [
        (extraOptions.declare schema)
      ]
      ++ (extraOptions.inject schema {
        x.byName = {
          a = 1;
          b = "no";
        };
      })
    )).x.byName
  );
  extraRecordBadFieldInject = expectThrow (
    let
      schema = {
        x.service = {
          type = "record";
          fields = {
            name = {
              type = "string";
            };
            port = {
              type = "int";
            };
          };
        };
      };
    in
    (extraEval (
      [
        (extraOptions.declare schema)
      ]
      ++ (extraOptions.inject schema {
        x.service = {
          name = "log";
          port = "nope";
        };
      })
    )).x.service
  );
  extraRecordUndeclaredFieldInject = expectThrow (
    let
      schema = {
        x.service = {
          type = "record";
          fields = {
            name = {
              type = "string";
            };
          };
        };
      };
    in
    (extraEval (
      [
        (extraOptions.declare schema)
      ]
      ++ (extraOptions.inject schema {
        x.service = {
          name = "log";
          bogus = 1;
        };
      })
    )).x.service
  );
  extraRecordGoodInject =
    expectEq
      {
        name = "log";
        port = 8080;
      }
      (
        let
          schema = {
            x.service = {
              type = "record";
              fields = {
                name = {
                  type = "string";
                };
                port = {
                  type = "int";
                };
              };
            };
          };
        in
        (extraEval (
          [
            (extraOptions.declare schema)
          ]
          ++ (extraOptions.inject schema {
            x.service = {
              name = "log";
              port = 8080;
            };
          })
        )).x.service
      );

  # --- _lockChainLocked / _lockRootRev (inputs.nix) ---
  # The channel is reached root -> icedos -> cache-server in the config root lock.
  lockChainConfigLock = expectEq "abc" (
    (helpers._lockChainLocked {
      lock.nodes = {
        root.inputs.icedos = "icedos";
        icedos.inputs.cache-server = "cache-server";
        cache-server.locked.rev = "abc";
      };
      chain = [
        "icedos"
        "cache-server"
      ];
    }).rev
  );

  # A follows hop (array) resolves no node.
  lockChainFollowsIsNull = expectEq null (
    helpers._lockChainLocked {
      lock.nodes.root.inputs.icedos-core = [
        "icedos-config"
        "icedos"
      ];
      chain = [ "icedos-core" ];
    }
  );

  lockChainNoLockIsNull = expectEq null (
    helpers._lockChainLocked {
      lock = null;
      chain = [ "icedos" ];
    }
  );

  # Nix names a clashing node `nixpkgs_2`; the root input still resolves to it.
  lockRootRevDisambiguatedKey = expectEq "root-rev" (
    helpers._lockRootRev {
      lock.nodes = {
        root.inputs.nixpkgs = "nixpkgs_2";
        nixpkgs.locked.rev = "config-rev";
        nixpkgs_2.locked.rev = "root-rev";
      };
      name = "nixpkgs";
    }
  );

  lockRootRevMissing = expectEq "" (
    helpers._lockRootRev {
      lock.nodes.root.inputs = { };
      name = "home-manager";
    }
  );

  # --- _cacheRevLookup (inputs.nix) ---
  # Pure cache-channel lookup: exact key, else a "-<name>" suffixed node key.
  cacheRevExactKey = expectEq "abc" (
    helpers._cacheRevLookup {
      name = "plasmazones";
      url = "github:fuddlesworth/PlasmaZones";
      revs = {
        plasmazones = "abc";
      };
    }
  );

  cacheRevSuffixedKey = expectEq "abc" (
    helpers._cacheRevLookup {
      name = "plasmazones";
      url = "github:fuddlesworth/PlasmaZones";
      revs = {
        "icedos-github_icedos_kde-plasmazones" = "abc";
      };
    }
  );

  # Exact key wins over a suffixed one.
  cacheRevExactWinsOverSuffix = expectEq "e" (
    helpers._cacheRevLookup {
      name = "plasmazones";
      url = "github:fuddlesworth/PlasmaZones";
      revs = {
        "x-plasmazones" = "s";
        plasmazones = "e";
      };
    }
  );

  # { rev; repo; } entries guard the host repo; string entries pin on name alone.
  cacheRevRepoMatch = expectEq "abc" (
    helpers._cacheRevLookup {
      name = "jovian";
      url = "github:jovian-experiments/jovian-nixos";
      revs = {
        jovian = {
          rev = "abc";
          repo = "github:jovian-experiments/jovian-nixos";
        };
      };
    }
  );

  cacheRevRepoMismatch = expectEq "" (
    helpers._cacheRevLookup {
      name = "jovian";
      url = "github:someone/else";
      revs = {
        jovian = {
          rev = "abc";
          repo = "github:jovian-experiments/jovian-nixos";
        };
      };
    }
  );

  cacheRevRepoMismatchNonHostUrl = expectEq "" (
    helpers._cacheRevLookup {
      name = "plasmazones";
      url = "path:/local/tree";
      revs = {
        plasmazones = {
          rev = "abc";
          repo = "github:fuddlesworth/PlasmaZones";
        };
      };
    }
  );

  cacheRevUntracked = expectEq "" (
    helpers._cacheRevLookup {
      name = "nixpkgs";
      url = "github:nixos/nixpkgs";
      revs = {
        plasmazones = "abc";
      };
    }
  );

  # Two modules in different repos can share a leaf name; a string entry carries no
  # repo to disambiguate, so pick neither rather than pin one to the other's rev.
  cacheRevAmbiguousSuffixRefuses = expectEq "" (
    helpers._cacheRevLookup {
      name = "plasmazones";
      url = "github:fuddlesworth/PlasmaZones";
      revs = {
        "icedos-github_icedos_kde-plasmazones" = "kde";
        "icedos-github_icedos_desktop-plasmazones" = "desktop";
      };
    }
  );

  # Same ambiguity, but the `{ rev; repo; }` entries name their repo: the one
  # matching the url wins, not the lexicographically first key.
  cacheRevAmbiguousSuffixRepoDisambiguates = expectEq "kde" (
    helpers._cacheRevLookup {
      name = "plasmazones";
      url = "github:fuddlesworth/PlasmaZones";
      revs = {
        "icedos-github_icedos_kde-plasmazones" = {
          rev = "kde";
          repo = "github:fuddlesworth/PlasmaZones";
        };
        "icedos-github_icedos_desktop-plasmazones" = {
          rev = "desktop";
          repo = "github:someone/other";
        };
      };
    }
  );

  # _appendRev (inputs.nix): `_parseFlakeUrl`'s baseUrl keeps the query string, so a
  # rev must be spliced in front of it — concatenating would bury it inside `?dir=`.
  appendRevPlain = expectEq "github:o/r/deadbeef" (
    helpers._appendRev {
      baseUrl = "github:o/r";
      rev = "deadbeef";
    }
  );

  appendRevEmptyRevIsIdentity = expectEq "github:o/r?dir=x" (
    helpers._appendRev {
      baseUrl = "github:o/r?dir=x";
      rev = "";
    }
  );

  appendRevBeforeQuery = expectEq "github:o/r/deadbeef?dir=x" (
    helpers._appendRev {
      baseUrl = "github:o/r?dir=x";
      rev = "deadbeef";
    }
  );

  # End to end over the shape that actually reaches the cache pin.
  appendRevOnParsedUrlWithRefAndQuery = expectEq "github:o/r/deadbeef?dir=x" (
    helpers._appendRev {
      inherit (helpers._parseFlakeUrl "github:o/r/main?dir=x") baseUrl;
      rev = "deadbeef";
    }
  );

  # Git schemes spell the rev as a query parameter, so they extend the query
  # instead of gaining a path segment.
  appendRevGitScheme = expectEq "git+https://e.com/r.git?rev=deadbeef" (
    helpers._appendRev {
      baseUrl = "git+https://e.com/r.git";
      rev = "deadbeef";
      separator = "?rev=";
    }
  );

  appendRevGitSchemeWithQuery = expectEq "git+https://e.com/r.git?dir=x&rev=deadbeef" (
    helpers._appendRev {
      baseUrl = "git+https://e.com/r.git?dir=x";
      rev = "deadbeef";
      separator = "?rev=";
    }
  );

  # _appendRevSuffix (inputs.nix): `_getRevisionFromLock` returns a pre-formed
  # suffix, so the lock path needs the same query awareness as the bare-rev path.
  appendRevSuffixEmptyIsIdentity = expectEq "github:o/r?dir=x" (
    helpers._appendRevSuffix "github:o/r?dir=x" ""
  );

  appendRevSuffixPathSegment = expectEq "github:o/r/deadbeef" (
    helpers._appendRevSuffix "github:o/r" "/deadbeef"
  );

  # The lock's "/<rev>" must land before the query, not inside it.
  appendRevSuffixPathSegmentBeforeQuery = expectEq "github:o/r/deadbeef?dir=x" (
    helpers._appendRevSuffix "github:o/r?dir=x" "/deadbeef"
  );

  # narHash pins are query params; with no existing query they start one.
  appendRevSuffixNarHash = expectEq "github:o/r?narHash=sha256-x" (
    helpers._appendRevSuffix "github:o/r" "?narHash=sha256-x"
  );

  # ...and with one already present they must join it, not open a second `?`.
  appendRevSuffixNarHashJoinsQuery = expectEq "github:o/r?dir=x&narHash=sha256-x" (
    helpers._appendRevSuffix "github:o/r?dir=x" "?narHash=sha256-x"
  );

  appendRevSuffixGitRevJoinsQuery = expectEq "git+https://e.com/r.git?dir=x&rev=deadbeef" (
    helpers._appendRevSuffix "git+https://e.com/r.git?dir=x" "?rev=deadbeef"
  );

  # Two entries claiming the same repo are only unambiguous while they agree.
  cacheRevRepoMatchedDisagreeRefuses = expectEq "" (
    helpers._cacheRevLookup {
      name = "plasmazones";
      url = "github:fuddlesworth/PlasmaZones";
      revs = {
        "icedos-a-plasmazones" = {
          rev = "one";
          repo = "github:fuddlesworth/PlasmaZones";
        };
        "icedos-b-plasmazones" = {
          rev = "two";
          repo = "github:fuddlesworth/PlasmaZones";
        };
      };
    }
  );

  # modules/options.nix defaults `githubTokenPath` to this and README/AGENTS.md
  # quote the path, so a drift here must fail rather than pass silently.
  githubTokenPathConstant = expectEq "/etc/icedos-github-token" icedosLib.GITHUB_TOKEN_PATH;

  # A bare trailing `?` is an empty query: no stray `?` after a path splice...
  appendRevSuffixBareQuestionMarkPathSegment = expectEq "github:o/r/deadbeef" (
    helpers._appendRevSuffix "github:o/r?" "/deadbeef"
  );

  # ...and no `?&` when the suffix is itself a query param.
  appendRevSuffixBareQuestionMarkQueryParam = expectEq "github:o/r?narHash=sha256-x" (
    helpers._appendRevSuffix "github:o/r?" "?narHash=sha256-x"
  );

  cacheRevRepoMatchedAgreeIsFine = expectEq "same" (
    helpers._cacheRevLookup {
      name = "plasmazones";
      url = "github:fuddlesworth/PlasmaZones";
      revs = {
        "icedos-a-plasmazones" = {
          rev = "same";
          repo = "github:fuddlesworth/PlasmaZones";
        };
        "icedos-b-plasmazones" = {
          rev = "same";
          repo = "github:fuddlesworth/PlasmaZones";
        };
      };
    }
  );

  # --- tips bottom bar (icedos.system.tips) --------------------------------
  tipsDisabled =
    expectEq
      {
        head = "";
        foot = "";
      }
      (tipsFor {
        enable = false;
        list = [ "a tip" ];
      });

  tipsEmptyList =
    expectEq
      {
        head = "";
        foot = "";
      }
      (tipsFor {
        enable = true;
        list = [ ];
      });

  tipsEnabledHeadHasTrap = expectOk (lib.strings.hasInfix "trap _icedos_tip EXIT" tipsSampleHead);

  tipsBarPinsTipAndRegion = expectOk (
    lib.strings.hasInfix "printf '\\033[?7l\\033[%d;1H\\033[K%b%s%b\\033[?7h'" tipsSampleHead
    && lib.strings.hasInfix "printf '\\033[1;%dr'" tipsSampleHead
    && lib.strings.hasInfix "stty size </dev/tty" tipsSampleHead
    && lib.strings.hasInfix "\\033[r\\033[%d;1H\\n" tipsSampleHead
    && lib.strings.hasInfix "printf '\\033[6n' >/dev/tty" tipsSampleHead
    && lib.strings.hasInfix "read -rsdR -t 0.2" tipsSampleHead
  );

  # A reply that misses the 0.2s window would be swallowed by the next `read`
  # a leaf runs, so every failed query drains the terminal first.
  tipsCprDrainsOnTimeout = expectOk (
    lib.strings.hasInfix "_icedos_drain_tty() {" tipsSampleHead
    && lib.strings.hasInfix "read -rs -t 0.05 -n 4096 junk </dev/tty" tipsSampleHead
    && lib.strings.hasInfix "[ -n \"$p\" ] || _icedos_drain_tty" tipsSampleHead
  );

  # No cursor row means no bar: scrolling blind would wipe the visible screen,
  # so the tip degrades to a plain trailing line instead.
  tipsFallsBackToPlainLine = expectOk (
    lib.strings.hasInfix "_icedos_tip_plain=1" tipsSampleHead
    && lib.strings.hasInfix "printf '%b%s%b\\n' \"$DIM_GREEN\"" tipsSampleHead
    && !lib.strings.hasInfix "i=$rows" tipsSampleHead
  );

  # The marker only suppresses nested bars while one is actually pinned; an
  # exec'd child that runs icedos again must be able to pin its own.
  tipsClearsActiveMarkerOnRestore = expectOk (
    lib.strings.hasInfix "export ICEDOS_TIP_ACTIVE=1" tipsSampleHead
    && lib.strings.hasInfix "unset ICEDOS_TIP_ACTIVE" tipsSampleHead
  );

  # The marker lands in an `env`/`sudo` argument list, so unquoted it word-splits
  # and a crafted value injects assignments into the re-run as another user.
  tipsMarkerForwardQuoted =
    let
      owner = tipsLib.requireConfigOwner;
    in
    expectOk (
      lib.strings.hasInfix "\"ICEDOS_TIP_ACTIVE=\${ICEDOS_TIP_ACTIVE:-}\"" owner
      && !lib.strings.hasInfix " ICEDOS_TIP_ACTIVE=\${" owner
    );

  tipsFootPreservesStatus =
    expectEq "_icedos_tip_rc=$?\n_icedos_tip\nexit \"$_icedos_tip_rc\"\n"
      (tipsFor {
        enable = true;
        list = [ "a tip" ];
      }).foot;

  # Signals must restore the region too; INT stays untrapped so leaves keep
  # their own graceful Ctrl-C handling.
  tipsSignalTrapsRestore = expectOk (
    lib.strings.hasInfix "trap '_icedos_tip; exit $((128 + 15))' TERM" tipsSampleHead
    && lib.strings.hasInfix "trap '_icedos_tip; exit $((128 + 1))' HUP" tipsSampleHead
    && lib.strings.hasInfix "trap '_icedos_tip; exit $((128 + 3))' QUIT" tipsSampleHead
  );

  # An exec must finalize first or the region survives it. Counting guarded
  # execs alone would miss an unguarded one, so compare against the total.
  tipsExecLeavesFinalize =
    let
      sources = lib.concatMapStrings builtins.readFile [
        ../modules/rebuild.nix
        ../modules/nix.nix
        ../modules/repl.nix
        ../modules/git.nix
        ../modules/nh.nix
      ];
      count = pattern: (builtins.length (builtins.split pattern sources) - 1) / 2;
      # Every command position, not just line start (which misses `then exec …`)
      # and not any position (which counts "and exec its main binary" in prose).
      total = count "(\n[ \t]*|; +|then +|else +|do +|&& +|[|][|] +)exec ";
      guarded = count "&& _icedos_tip[ \t]*(\n[ \t]*|; *)exec ";
    in
    expectOk (total > 0 && guarded == total);

  # The file list above is hand-maintained, so pin `tipsCommands`: growing it
  # trips here until the new leaf's module joins `tipsExecLeavesFinalize`.
  tipsCommandsPinned = expectOk (
    lib.strings.hasInfix ''tipsCommands = [ "rebuild" ];'' (builtins.readFile ../modules/toolset.nix)
  );

  # Leaves with their own EXIT trap compose the finalize in, and _icedos_tip
  # no-ops once shown, so signal traps cannot double-scroll.
  tipsTrapComposition = expectOk (
    lib.strings.hasInfix "command -v _icedos_tip" (builtins.readFile ../modules/git.nix)
    && lib.strings.hasInfix "command -v _icedos_tip" (builtins.readFile ../modules/nh.nix)
    && lib.strings.hasInfix "_icedos_tip_shown" tipsSampleHead
    && lib.strings.hasInfix "[ \"$_icedos_tip_shown\" -eq 1 ] && return 0" tipsSampleHead
  );

  # rpull's redraw must not erase to end of screen, and must save/restore with
  # DECSC — SCOSC is not universal, and `\0337` is one octal byte to `printf %b`.
  tipsRendererPreservesBar =
    let
      git = builtins.readFile ../modules/git.nix;
    in
    expectOk (
      !lib.strings.hasInfix "\\033[J" git
      && lib.strings.hasInfix "\\e7" git
      && lib.strings.hasInfix "\\e8" git
      && !lib.strings.hasInfix "\\033[s" git
      && !lib.strings.hasInfix "\\033[u" git
    );

  # The list is embedded via escapeShellArg, so a quote in a tip must not
  # survive verbatim into the generated script.
  tipsEscapesQuotes = expectOk (!lib.strings.hasInfix "it's" (tipsHead [ "it's broken" ]));

  # The bar prints onto one pinned row, so a newline reaching it would scroll
  # the screen and leave the region without its bar.
  tipsCollapsesNewlines = expectOk (lib.strings.hasInfix "'💡: a b c'" (tipsHead [ "a\nb\tc" ]));

  # Every tip must be embedded; rotation happens at runtime. `one` etc. appear
  # nowhere else in the snippet, so bare presence is a safe check here.
  tipsAllEmbedded =
    let
      head = tipsHead [
        "one"
        "two"
        "three"
      ];
    in
    expectOk (
      lib.strings.hasInfix "one" head
      && lib.strings.hasInfix "two" head
      && lib.strings.hasInfix "three" head
    );

  # Bare strings and title-less records take the lamp default, an explicit
  # title renders "title: message", and an empty title drops both.
  tipsRenderVariants = expectOk (
    lib.strings.hasInfix "'💡: bare'" (tipsHead [ "bare" ])
    && lib.strings.hasInfix "'💡: implicit'" (tipsHead [ { message = "implicit"; } ])
    && lib.strings.hasInfix "'note: titled'" (tipsHead [
      {
        title = "note";
        message = "titled";
      }
    ])
    # escapeShellArg leaves a shell-safe word unquoted, so the empty-title tip
    # has to be matched bare rather than inside the quotes the others get.
    && lib.strings.hasInfix "plain\n)" (tipsHead [
      {
        title = "";
        message = "plain";
      }
    ])
    && !lib.strings.hasInfix "💡: plain" (tipsHead [
      {
        title = "";
        message = "plain";
      }
    ])
  );

  # The prefix must come from CLR_LINE, blanked for a non-terminal stdout, or
  # `icedos rebuild | cat` grows literal escape codes.
  preludeClearLineStripped =
    let
      prelude = builtins.readFile ../lib/prelude.sh;
    in
    expectOk (
      lib.strings.hasInfix "CLR_LINE='\\033[2K\\r'" prelude
      && lib.strings.hasInfix "CLR_LINE=''" prelude
      && !lib.strings.hasInfix "\\033[2K" (builtins.readFile ../modules/rebuild.nix)
    );

  # `nix run path:.` copies the dir to the store before it can fail, so both the
  # --dir and the cwd fallback must check for a mkIceDOS flake first.
  rebuildChecksFlakeBeforeNixRun =
    let
      script = builtins.readFile ../modules/rebuild.nix;
      checks = lib.length (lib.splitString ''require_icedos_flake "'' script) - 1;
      runs = lib.length (lib.splitString "nix run path:." script) - 1;
    in
    expectOk (lib.strings.hasInfix "=~ \\.lib\\.mkIceDOS" script && checks == runs && runs == 2);

  configFilesOrder = expectOk (
    map (f: f.rel) (import ../lib/config/config-files.nix (toString ./fixtures/config-order)) == [
      "config.toml"
      "configs/b.toml"
      "configs/a.toml"
      "configs/sub/d.toml"
      "configs/c.toml"
    ]
  );

  configFilesStripOrder = expectOk (
    builtins.all (f: !(f.content ? order || f.content ? enable)) (
      import ../lib/config/config-files.nix (toString ./fixtures/config-order)
    )
  );

  configFilesRejectBadOrder = expectOk (
    !(builtins.tryEval (
      builtins.deepSeq (import ../lib/config/config-files.nix (toString ./fixtures/config-order-bad)) true
    )).success
  );

  missingModuleNestedConfigFile =
    expectEq
      ''
        referenced icedos modules do not exist

        configs/applications/config.toml — remove or fix these in your repository `modules` lists:

          github:icedos/apps -> module "peos"''
      (missingModulesError {
        configFiles = import ../lib/config/config-files.nix (toString ./fixtures/config-missing-module);
        missing = [ (missingConfigEntry "github:icedos/apps" "peos") ];
      });

  missingModuleListedInTwoFiles =
    expectEq
      ''
        referenced icedos modules do not exist

        config.toml — remove or fix these in your repository `modules` lists:

          github:icedos/apps -> module "peos"

        configs/b.toml — remove or fix these in your repository `modules` lists:

          github:icedos/apps -> module "peos"''
      (missingModulesError {
        configFiles = [
          (missingConfigFile "config.toml" "github:icedos/apps" [ "peos" ])
          (missingConfigFile "configs/a.toml" "github:icedos/apps" [ "btop" ])
          (missingConfigFile "configs/b.toml" "github:icedos/apps" [ "peos" ])
          (missingConfigFile "configs/c.toml" "github:icedos/gaming" [ "peos" ])
        ];
        missing = [ (missingConfigEntry "github:icedos/apps" "peos") ];
      });

  missingModuleUnattributed =
    expectEq
      ''
        referenced icedos modules do not exist

        config files — remove or fix these in your repository `modules` lists:

          github:icedos/apps -> module "peos"''
      (missingModulesError {
        configFiles = [ ];
        missing = [ (missingConfigEntry "github:icedos/apps" "peos") ];
      });

  missingModuleDependencyView =
    expectEq
      ''
        referenced icedos modules do not exist

        module dependencies — declared by a module, report upstream:

          github:icedos/apps -> module "steam" -> dependency "ghost"''
      (missingModulesError {
        configFiles = [ ];
        missing = [
          {
            name = "ghost";
            url = "github:icedos/apps";
            override = null;
            origin = {
              kind = "module";
              module = "steam";
              repo = "github:icedos/apps";
              repoOverride = null;
              optional = false;
            };
          }
        ];
      });

  orderLists =
    let
      inherit (lib) mkOption types;
      list = types.listOf types.str;
      option = type: mkOption { inherit type; };
      submodule = options: types.submodule { inherit options; };

      schema.options.root = {
        plain = option list;
        nullable = option (types.nullOr list);
        one = option (submodule {
          x = option list;
        });
        two = option (submodule {
          y = option (submodule {
            x = option list;
          });
        });
        users = option (
          types.attrsOf (submodule {
            x = option list;
          })
        );
        map = option (types.attrsOf list);
        raw = option types.attrs;
      };

      file =
        index: name:
        { options, ... }:
        {
          config.root = import ../lib/config/order-lists.nix lib index options.root {
            plain = [ name ];
            nullable = [ name ];
            one.x = [ name ];
            two.y.x = [ name ];
            users.u.x = [ name ];
            map.m = [ name ];
            raw.${name} = [ name ];
          };
        };

      root =
        (lib.evalModules {
          modules = [
            schema
            {
              imports = lib.imap0 file [
                "a"
                "b"
                "c"
              ];
            }
          ];
        }).config.root;

      expected = [
        "a"
        "b"
        "c"
      ];
    in
    expectOk (
      lib.all (v: v == expected) [
        root.plain
        root.nullable
        root.one.x
        root.two.y.x
        root.users.u.x
        root.map.m
      ]
      && root.raw.a == [ "a" ]
    );

  tipsResizeTrap = expectOk (
    lib.strings.hasInfix "trap _icedos_tip_winch WINCH" (tipsHead [ "one" ])
  );

  # Regression coverage for the wrapped-tip machinery: wrap helpers and the
  # too-small fallback are wired in, and the pinned CSI sequence stays intact.
  tipsWrapGeometry =
    let
      sample = tipsSampleHead;
      countIn = needle: (builtins.length (lib.strings.splitString needle sample)) - 1;
      pin = "printf '\\033[?7l\\033[%d;1H\\033[K%b%s%b\\033[?7h'";
    in
    expectOk (
      countIn pin == 3
      && countIn "tip_rows=$(_icedos_tip_wrap_rows" == 2
      && countIn "[ \"$tip_rows\" -gt \"$((rows - 3))\" ]" == 2
      && countIn "max=$(( cols - 2 ))" == 2
      && countIn "printf '\\033[1;%dr' \"$((rows - 1))\"" == 1
      && countIn "printf '\\033[1;%dr' \"$((rows - tip_rows))\"" == 2
      && lib.strings.hasInfix "truncate=1" sample
      && !lib.strings.hasInfix "_icedos_max" sample
      && !lib.strings.hasInfix "vislen" sample
    );

  gcLibPublicFunctions =
    let
      gcSh = (import ../lib/bash.nix { inherit lib; }).bash.gcLib;
      funcs = [
        "gc_section"
        "gc_ok"
        "gc_del"
        "gc_skip"
        "gc_del_entry"
        "gc_freed_kb"
        "gc_commit"
        "gc_human_kb"
      ];
    in
    expectOk (lib.all (fn: lib.strings.hasInfix "${fn}()" gcSh) funcs);

  gcHookPathsContainsGcLib =
    let
      nhSource = builtins.readFile ../modules/nh.nix;
      gcLib = (import ../lib/bash.nix { inherit lib; }).bash.gcLib;
      mockHookPaths =
        name: scripts:
        lib.imap0 (i: s: "mock-script-${name}-${toString i}: ${prelude}\n${gcLib}\n${s}") scripts;
      prelude = (import ../lib/bash.nix { inherit lib; }).bash.prelude;
      rendered = builtins.head (mockHookPaths "test" [ "echo my-hook" ]);
    in
    expectOk (
      lib.strings.hasInfix "hookPaths =" nhSource
      && lib.strings.hasInfix ''"''${prelude}\n''${gcLib}\n''${s}"'' nhSource
      && lib.strings.hasInfix gcLib rendered
    );

  gcRootHooksOptionsAndService =
    let
      mockIcedosLib =
        (import ../lib/options/helpers.nix {
          inherit lib;
          icedosLib = {
            abortIf = icedosLib.abortIf;
            validate = validate;
          };
        })
        // (import ../lib/bash.nix { inherit lib; })
        // (import ../lib/color.nix {
          inherit lib;
          self = "core";
          icedosLib = { };
        })
        // (import ../lib/users.nix {
          inherit lib;
          self = "core";
          icedosLib = { };
        });

      optionsModule = import ../modules/options.nix {
        icedosLib = mockIcedosLib;
        inherit lib;
        inputs.icedos-config = ./.;
      };

      dummyPkgs = {
        util-linux = "/stub-util-linux";
        coreutils = "/stub-coreutils";
        bash = "/stub-bash";
        nh = "/stub-nh";
        writeShellScript = name: text: "/stub-${name}";
        writeShellScriptBin = name: text: "/stub-${name}";
      };

      evalWith =
        extraConfig:
        (lib.evalModules {
          modules = [
            optionsModule
            (import ../modules/nh.nix)
            {
              options.icedos.configurationLocation = lib.mkOption {
                type = lib.types.str;
                default = "/tmp";
              };
              options.programs.nh.enable = lib.mkOption {
                type = lib.types.bool;
                default = false;
              };
              options.programs.nh.clean.enable = lib.mkOption {
                type = lib.types.bool;
                default = false;
              };
              options.programs.nh.clean.extraArgs = lib.mkOption {
                type = lib.types.str;
                default = "";
              };
              options.programs.nh.clean.dates = lib.mkOption {
                type = lib.types.str;
                default = "";
              };
              options.systemd.services = lib.mkOption {
                type = lib.types.attrsOf lib.types.attrs;
                default = { };
              };
              config = {
                _module.args = {
                  pkgs = dummyPkgs;
                  icedosLib = mockIcedosLib;
                };
                icedos.system.gc.automatic = true;
              }
              // extraConfig;
            }
          ];
        }).config;

      defaultEval = evalWith { };
      hookEval = evalWith {
        icedos.system.gc.hooks = {
          rootPreGc = [ "echo pre" ];
          rootPostGc = [ "echo post" ];
        };
      };

      serviceOf = eval: eval.systemd.services.nh-clean.serviceConfig;
      hasRootHook =
        name: list:
        lib.any (
          entry: lib.strings.hasInfix "icedos-hook-${name}-0" entry && lib.strings.hasInfix "USER=root" entry
        ) list;
      gcScript =
        eval: (lib.findFirst (c: c.command == "gc") null eval.icedos.system.toolset.commands).script;
    in
    expectOk (
      defaultEval.icedos.system.gc.hooks.rootPreGc == [ ]
      && defaultEval.icedos.system.gc.hooks.rootPostGc == [ ]
      && !hasRootHook "rootPostGc" (serviceOf defaultEval).ExecStartPost
      && hasRootHook "rootPreGc" (serviceOf hookEval).ExecStartPre
      && hasRootHook "rootPostGc" (serviceOf hookEval).ExecStartPost
      && lib.strings.hasInfix "icedos-hook-rootPreGc-0" (gcScript hookEval)
      && lib.strings.hasInfix "icedos-hook-rootPostGc-0" (gcScript hookEval)
      && !lib.strings.hasInfix "icedos-hook-root" (gcScript defaultEval)
    );
  # --- sibling *.toml defaults: config.toml + list templates ---------------
  moduleCfgTemplateSilent = expectOk (
    let
      cfg = import ../lib/config/module-config.nix {
        config = { };
        file = ./module-cfg/templated/icedos.nix;
        inherit lib;
      };
    in
    cfg.test.gated.extra == true && !(cfg.test ? items)
  );

  moduleCfgTemplateFilled =
    expectEq
      [
        {
          name = "a";
          comment = "from-template";
          enabled = true;
        }
      ]
      (
        (import ../lib/config/module-config.nix {
          config = {
            test.items = [ { name = "a"; } ];
          };
          file = ./module-cfg/templated/icedos.nix;
          inherit lib;
        }).test.items
      );

  # build.toml lists a repo (`repositories`), so it is an example fragment: ignored.
  moduleCfgBuildFragmentIgnored = expectOk (
    let
      cfg = import ../lib/config/module-config.nix {
        config = { };
        file = ./module-cfg/templated/icedos.nix;
        inherit lib;
      };
    in
    !(cfg ? repositories) && cfg.test.gated.extra == true
  );

  # A sibling TOML with no `icedos` root is not a defaults file.
  moduleCfgNoIcedosRootIgnored = expectOk (
    !(
      (import ../lib/config/module-config.nix {
        config = { };
        file = ./module-cfg/templated/icedos.nix;
        inherit lib;
      })
        ? title
    )
  );

  # Only a template TOML, no config.toml: `cfg` is just the user config.
  moduleCfgTemplateOnly = expectEq { test.other = 1; } (
    import ../lib/config/module-config.nix {
      config = {
        test.other = 1;
      };
      file = ./module-cfg/template-only/icedos.nix;
      inherit lib;
    }
  );

  # config.toml is never a list template: a module whose whole default is one
  # `[[icedos.test.items]]` item keeps that list in `cfg` while the user is silent.
  moduleCfgConfigTomlSingleItem =
    expectEq
      [
        {
          name = "only";
          comment = "from-config-toml";
        }
      ]
      (
        (import ../lib/config/module-config.nix {
          config = { };
          file = ./module-cfg/single-item/icedos.nix;
          inherit lib;
        }).test.items
      );

  # --- `cfg` import arg (lib/config/module-config.nix) ----------------------
  # Sibling config.toml defaults `test.gated = true`; the user config wins.
  moduleCfgDefault = expectEq true (
    (import ../lib/config/module-config.nix {
      config = {
        users.ice = { };
      };
      file = ./module-cfg/gated/icedos.nix;
      inherit lib;
    }).test.gated
  );

  moduleCfgUserOff = expectEq false (
    (import ../lib/config/module-config.nix {
      config = {
        test.gated = false;
      };
      file = ./module-cfg/gated/icedos.nix;
      inherit lib;
    }).test.gated
  );

  moduleCfgGatedInput = expectOk (
    let
      icedos' = mkIcedos { };
      mod = lib.findFirst (m: m.meta.name == "gated") null (
        icedos'._loadModulesFromRepo {
          url = "github:test/cfg";
          files = [ ./module-cfg/gated/icedos.nix ];
        }
      );
      subs = icedos'._getModuleInputs [ mod ];
      deps = icedos'._getModuleDependencies {
        inherit mod;
        fetchDependencies = true;
        fetchOptionalDependencies = false;
      };
    in
    lib.length subs == 1
    && (builtins.head subs).subFlakeName == "icedos-github_test_cfg-gated"
    && lib.strings.hasInfix "github:test/heavy" (builtins.head subs).text
    && map (d: d.modules) deps == [ [ "dep" ] ]
  );

  moduleCfgGatedOffByUser = expectOk (
    let
      icedos' = mkIcedos { test.gated = false; };
      mod = lib.findFirst (m: m.meta.name == "gated") null (
        icedos'._loadModulesFromRepo {
          url = "github:test/cfg";
          files = [ ./module-cfg/gated/icedos.nix ];
        }
      );
    in
    icedos'._getModuleInputs [ mod ] == [ ]
    && mod.inputs == { }
    &&
      icedos'._getModuleDependencies {
        inherit mod;
        fetchDependencies = true;
        fetchOptionalDependencies = false;
      } == [ ]
  );

  # --- `loaded` view: function-form `dependencies`/`inputs` (fixed point) ----

  # Keyed by `_repoInfo.url` in `_getModuleKey` form; `fetchUrl` changes no key.
  loadedViewKeyForm = expectOk (
    let
      icedos' = mkIcedos { };
      view = icedos'._loadedView [ loadedEarly ];
    in
    view == {
      "github:test/loaded/early" = true;
    }
    && icedos'._getModuleKey "github:test/loaded" "early" == "github:test/loaded/early"
  );

  loadedDependencyGateOff = expectEq [ [ "early" ] ] (
    let
      icedos' = mkIcedos { };
    in
    loadedDepNames icedos' { } loadedGate
  );

  # `early` in the view unlocks `late`: the seam the fixed point feeds on.
  loadedDependencyGateOn =
    expectEq
      [
        [ "early" ]
        [ "late" ]
      ]
      (
        let
          icedos' = mkIcedos { };
        in
        loadedDepNames icedos' (icedos'._loadedView [ loadedEarly ]) loadedGate
      );

  # One pass cannot see `late`; the loop reruns and returns the settled pass.
  loadedFixedPointSettles = expectEq [ "early" "late" ] (
    let
      icedos' = mkIcedos { };
      run = view: {
        modules = [ loadedEarly ] ++ lib.optional (view ? "github:test/loaded/early") loadedLate;
      };
    in
    map (m: m.meta.name)
      (icedos'._resolveFixedPoint {
        inherit run;
        keyOf = loadedKeyOf;
      }).modules
  );

  # A condition that can also remove a module has no least fixed point.
  loadedFixedPointNonMonotoneThrows = expectThrow (
    let
      icedos' = mkIcedos { };
      run = view: {
        modules =
          if view ? "github:test/loaded/early" then
            [ ]
          else
            [
              loadedEarly
              loadedLate
            ];
      };
    in
    map (m: m.meta.name)
      (icedos'._resolveFixedPoint {
        inherit run;
        keyOf = loadedKeyOf;
      }).modules
  );

  # Function-form `inputs` gets the same view as `dependencies`.
  loadedInputGateOff = expectOk (
    let
      icedos' = mkIcedos { };
      subs = icedos'._getModuleInputs [ loadedGate ];
      text = (builtins.head subs).text;
    in
    lib.length subs == 1
    && lib.strings.hasInfix "/input-a" text
    && !(lib.strings.hasInfix "input-b" text)
  );

  # Same modules, different order: the gated input must not change.
  loadedInputGateOnOrderIndependent = expectOk (
    let
      icedos' = mkIcedos { };
      gateText =
        modules:
        (lib.findFirst (s: s.subFlakeName == "icedos-github_test_loaded-gate") null (
          icedos'._getModuleInputs modules
        )).text;
      forward = gateText [
        loadedGate
        loadedEarly
        loadedLate
      ];
      backward = gateText [
        loadedLate
        loadedEarly
        loadedGate
      ];
    in
    lib.strings.hasInfix "input-b" forward && forward == backward
  );

  usersOptionValidUser = expectOk ((evalUsersOption "valid").valid.enable == true);

  usersOptionInvalidUser = expectThrowMatch (evalUsersOption "invalid") "user(s) invalid not defined in icedos.users";
}
