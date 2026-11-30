# Fixture: no config.toml at all, only a list-template TOML next to it.
{
  cfg,
  lib,
  ...
}:

{
  # Proves `cfg` is total when the only sibling TOML is a template.
  inputs = lib.optionalAttrs (cfg.test.maybe.enable or false) { heavy.url = "github:test/heavy"; };

  meta.name = "template-only";
}
