# Helix as one static file. It normally loads each language's grammar as a shared library,
# which a static program can't do, so the grammars below are linked in instead.
{ pkgs, vm }:
let
  inherit (pkgs) lib;
  languages = [
    "bash" "c" "comment" "cpp" "css" "diff" "html" "javascript" "json" "make"
    "markdown" "markdown-inline" "nix" "python" "rust" "toml"
  ];
  # Not grammars, but the queries of the languages above inherit from them
  sharedQueries = [ "ecma" "_javascript" "_jsx" ];
  themes = [ "base16_transparent" "catppuccin_mocha" "gruvbox" "onedark" "tokyonight" ];

  locked = lib.importJSON "${pkgs.path}/pkgs/by-name/he/helix/grammars.json";
  symbol = name: "tree_sitter_" + lib.replaceStrings [ "-" ] [ "_" ] name;

  grammarSource = name: let g = locked.${name}; in pkgs.${g.nurl.fetcher} g.nurl.args;

  grammars = vm.stdenv.mkDerivation {
    name = "helix-grammars-static";
    dontUnpack = true;
    buildPhase = lib.concatMapStrings (
      name:
      let
        g = locked.${name};
        src = grammarSource name;
        dir = lib.concatStringsSep "/" (lib.filter (p: p != null) [ "${src}" g.subpath "src" ]);
      in
      ''
        for f in parser scanner; do
          [ -e ${dir}/$f.c ] && $CC -O2 -std=gnu11 -w -I${dir} -c ${dir}/$f.c -o ${name}-$f.o
        done
        if [ -e ${dir}/scanner.cc ]; then echo "${name} needs C++"; exit 1; fi
        # Scanners share helper names, so only the entry point stays visible, plus the
        # pc thunks, which GCC expects every object to share
        $LD -r ${name}-*.o -o ${name}.all.o
        $OBJCOPY -w --keep-global-symbol=${symbol name} --keep-global-symbol='__x86.get_pc_thunk.*' ${name}.all.o
      ''
    ) languages;
    installPhase = ''
      mkdir -p $out/lib
      $AR rcsD $out/lib/libgrammars.a *.all.o
    '';
  };

  malloc = vm.stdenv.mkDerivation {
    name = "mimalloc-object";
    inherit (pkgs.mimalloc) src;
    dontConfigure = true;
    buildPhase = "$CC -O2 -DNDEBUG -DMI_MALLOC_OVERRIDE -DMI_LIBC_MUSL=1 -fno-builtin-malloc -Iinclude -c src/static.c -o malloc.o";
    installPhase = "mkdir -p $out/lib && $AR rcsD $out/lib/libfastmalloc.a malloc.o";
  };

  helix = vm.helix-unwrapped.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      python3 -I ${pkgs.writeText "link-grammars.py" ''
        import re
        path = "helix-loader/src/grammar.rs"
        text = open(path).read()
        start = text.index("    let mut rel_library_path = PathBuf::new()")
        end = text.index("\n}\n", start)
        text = text[:start] + "    Ok(linked_grammar(name))" + text[end:] + """
        // Helix's build scripts run on the build machine and include this file too
        #[cfg(target_arch = "x86")]
        extern "C" {
        ${lib.concatMapStrings (n: "    fn ${symbol n}() -> Grammar;\n") languages}
        }

        #[cfg(not(target_arch = "x86"))]
        fn linked_grammar(_: &str) -> Option<Grammar> {
            None
        }

        #[cfg(target_arch = "x86")]
        fn linked_grammar(name: &str) -> Option<Grammar> {
            Some(unsafe {
                match name {
        ${lib.concatMapStrings (n: "            \"${n}\" => ${symbol n}(),\n") languages}
                    _ => return None,
                }
            })
        }
        """
        open(path, "w").write(text)

        path = "helix-loader/build.rs"
        text = open(path).read()
        text = text.replace("fn main() {", """fn main() {
            if std::env::var("CARGO_CFG_TARGET_ARCH").unwrap() == "x86" {
                println!("cargo:rustc-link-search=native=${grammars}/lib");
                println!("cargo:rustc-link-lib=static=grammars");
                  // musl's malloc is slow. All of it, so that it replaces malloc everywhere
                  println!("cargo:rustc-link-search=native=${malloc}/lib");
                  println!("cargo:rustc-link-lib=static:+whole-archive=fastmalloc");
            }""", 1)
        open(path, "w").write(text)
      ''}
    '';
    nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.buildPackages.python3 ];
    doCheck = false;
    doInstallCheck = false;
    env = (old.env or { }) // {
      CARGO_PROFILE_RELEASE_OPT_LEVEL = "3";
      CARGO_PROFILE_RELEASE_LTO = "thin";
      CARGO_PROFILE_RELEASE_STRIP = "symbols";
    };
  });
in
{
  inherit helix grammars malloc;
  # For the licences
  grammarSources = lib.genAttrs languages grammarSource;
  crates = helix.cargoDeps;
  files = ''
    install -Dm755 ${helix}/bin/hx -t $out/bin
    rt=$out/share/helix
    mkdir -p $rt/{queries,themes}
    for l in ${lib.escapeShellArgs (languages ++ sharedQueries)}; do
      [ -d ${helix.src}/runtime/queries/$l ] && cp -r --no-preserve=mode ${helix.src}/runtime/queries/$l $rt/queries/
    done
    for t in ${lib.escapeShellArgs themes}; do
      cp --no-preserve=mode ${helix.src}/runtime/themes/$t.toml $rt/themes/
    done
    # Dimmed grey line numbers disappear on a see-through window
    substituteInPlace $rt/themes/base16_transparent.toml \
      --replace-fail '"ui.linenr" = { modifiers = ["dim"] }' '"ui.linenr" = "gray"' \
      --replace-fail '"ui.selection" = { bg = "gray" }' '"ui.selection" = { bg = "black" }'
    cp --no-preserve=mode ${helix.src}/runtime/tutor $rt/
  '';
}
