{ pkgs, ... }: let n = 42; in {
  text = ''first
    # literal
  ''; # comment
  path = ./src/file.nix; value = true;
}
