# Fixture: config.toml scalar defaults + a list template + files that must be ignored.
{
  cfg,
  icedosLib,
  lib,
  ...
}:

{
  options.icedos.test = {
    gated.extra = icedosLib.mkBoolOption {
      default = (builtins.fromTOML (builtins.readFile ./config.toml)).icedos.test.gated.extra;
    };
    items = icedosLib.mkSubmoduleListOption { default = [ ]; } {
      name = icedosLib.mkStrOption { default = ""; };
      comment = icedosLib.mkStrOption { default = ""; };
      enabled = icedosLib.mkBoolOption { default = false; };
    };
  };

  inputs = lib.optionalAttrs cfg.test.gated { heavy.url = "github:test/heavy"; };

  meta.name = "templated";
}
