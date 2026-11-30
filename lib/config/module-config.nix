# `cfg` for a module file: its sibling *.toml option defaults (the `icedos` root) with the
# raw user `config` merged on top. `config` itself keeps its shape.
{
  config,
  file,
  lib,
}:
let
  inherit (builtins)
    all
    attrNames
    concatMap
    filter
    foldl'
    head
    isAttrs
    isList
    length
    readDir
    readFile
    ;

  inherit (lib)
    attrByPath
    hasSuffix
    recursiveUpdate
    setAttrByPath
    ;

  dir = dirOf file;
  tomls = map (fileName: {
    inherit fileName;
    doc = fromTOML (readFile (dir + "/${fileName}"));
  }) (filter (hasSuffix ".toml") (attrNames (readDir dir)));

  # Defaults files have an `icedos` root but no `repositories`: build*.toml fragments
  # list the repo, so they are example config, not defaults.
  files = map (t: {
    inherit (t.doc) icedos;
    # config.toml holds the module's own option defaults and is never a list template:
    # a lone `[[path]]` item there is the default list, not per-item defaults.
    template = t.fileName != "config.toml" && isTemplate t.doc.icedos;
  }) (filter (t: t.doc ? icedos && !(t.doc.icedos ? repositories)) tomls);

  leaves =
    path: v: if isAttrs v then concatMap (k: leaves (path ++ [ k ]) v.${k}) (attrNames v) else [ v ];
  isItem = v: isList v && length v == 1 && isAttrs (head v);

  # A template holds only `[[path]]` single-item defaults for a submodule list defaulting to `[ ]`,
  # e.g. the hardware repo's modules/network/samba/shares.toml (defaults for every share).
  isTemplate =
    icedos:
    let
      l = concatMap (k: leaves [ k ] icedos.${k}) (attrNames icedos);
    in
    l != [ ] && all isItem l;

  templateItems = concatMap (
    f:
    if !f.template then
      [ ]
    else
      let
        walk =
          path: v:
          if isAttrs v then
            concatMap (k: walk (path ++ [ k ]) v.${k}) (attrNames v)
          else
            [
              {
                p = path;
                item = head v;
              }
            ];
      in
      walk [ ] f.icedos
  ) files;

  plain = foldl' (acc: f: recursiveUpdate f.icedos acc) { } (filter (f: !f.template) files);

  # A template's item only fills fields of items that already exist (user or config.toml);
  # on its own it never adds an item.
  srcOf =
    p:
    let
      user = attrByPath p null config;
    in
    if isList user then user else attrByPath p null plain;
in
foldl' (
  acc: t:
  let
    src = srcOf t.p;
  in
  if isList src then
    recursiveUpdate acc (setAttrByPath t.p (map (i: recursiveUpdate t.item i) src))
  else
    acc
) (recursiveUpdate plain config) templateItems
