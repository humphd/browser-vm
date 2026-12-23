# The programs Alt+D offers. This is the only place to add one:
#
#   name, comment   what the launcher shows
#   exec            what it runs
#   minSize         optional: the page shrinks the text to fit this many columns x rows
#   files           shell that puts the program under $out/{bin,share,lib}
#   lazy            true: downloaded the first time someone opens it
#                   false: part of the image everyone downloads
{ pkgs, vm }:
let
  helix = import ./helix.nix { inherit pkgs vm; };
  nethack = import ./nethack.nix { inherit pkgs vm; };
in
{
  vim = {
    name = "Vim";
    comment = "Edit text, if you can quit";
    exec = "vim";
    lazy = false;
    files = ''
      install -Dm755 ${vm.vim}/bin/vim $out/bin/vim
      ln -s vim $out/bin/vi
      rt=$(echo ${vm.vim}/share/vim/vim[0-9]*)
      mkdir -p $out/share/vim/{syntax,colors,autoload,ftplugin,indent,plugin}
      cp $rt/{defaults,filetype,ftplugin,indent,ftoff}.vim $out/share/vim/
      cp $rt/colors/{default,habamax,lunaperche}.vim $out/share/vim/colors/
      cp -r $rt/colors/lists $out/share/vim/colors/ 2>/dev/null || true
      install -Dm644 $rt/autoload/dist/ft.vim -t $out/share/vim/autoload/dist
      for l in syntax synload syncolor nosyntax c cpp rust sh toml markdown html css javascript json make vim nix python conf diff; do
        for d in syntax ftplugin indent; do
          [ -e $rt/$d/$l.vim ] && cp $rt/$d/$l.vim $out/share/vim/$d/
        done
      done
      cp ${pkgs.writeText "vimrc" ''
        source $VIMRUNTIME/defaults.vim
        set background=dark termguicolors mouse=a
        set noswapfile viminfo=
      ''} $out/share/vim/vimrc
    '';
  };

  htop = {
    name = "htop";
    comment = "See what the machine is doing";
    exec = "htop";
    lazy = false;
    files = "install -Dm755 ${vm.htop}/bin/htop -t $out/bin";
  };

  nano = {
    name = "nano";
    comment = "Edit text, and quit easily";
    exec = "nano";
    lazy = false;
    files = "install -Dm755 ${vm.nano}/bin/nano -t $out/bin";
  };

  nnn = {
    name = "nnn";
    comment = "Browse files";
    exec = "nnn";
    lazy = false;
    # bin/nnn is a bash script around this one
    files = "install -Dm755 ${vm.nnn}/bin/.nnn-wrapped $out/bin/nnn";
  };

  helix = {
    name = "Helix";
    comment = "A modal editor written in Rust";
    exec = "hx";
    lazy = true;
    inherit (helix) files;
  };

  nethack = {
    name = "NetHack";
    comment = "Fetch the Amulet, or die trying";
    exec = "nethack";
    minSize = "80x24"; # the whole map
    lazy = true;
    inherit (nethack) files;
  };
}
