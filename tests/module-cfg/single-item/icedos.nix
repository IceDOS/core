# Fixture: the whole option default is a single `[[icedos.test.items]]` item in config.toml.
{
  icedosLib,
  ...
}:

{
  options.icedos.test.items =
    icedosLib.mkSubmoduleListOption
      {
        default = (builtins.fromTOML (builtins.readFile ./config.toml)).icedos.test.items;
      }
      {
        name = icedosLib.mkStrOption { default = ""; };
        comment = icedosLib.mkStrOption { default = ""; };
      };

  meta.name = "single-item";
}
