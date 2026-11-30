# Fixture: gates one input and one dependency on `cfg` (sibling config.toml + user config).
{
  cfg,
  icedosLib,
  lib,
  ...
}:

{
  options.icedos.test.gated = icedosLib.mkBoolOption {
    default = (builtins.fromTOML (builtins.readFile ./config.toml)).icedos.test.gated;
  };

  inputs = lib.optionalAttrs cfg.test.gated {
    heavy = {
      url = "github:test/heavy";
      flake = false;
    };
  };

  meta = {
    name = "gated";
    dependencies = lib.optionals cfg.test.gated [ { modules = [ "dep" ]; } ];
  };
}
