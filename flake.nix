{
  description = "Folio Photos — Sovereign photo library (Backblaze B2 + dgx-spark hub + pure Lean 4 LeanUI desktop + native Android/Razr client)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    lean-ui = {
      url = "github:lfglabs-dev/lean-ui/8974ca94661fdea948f06a5c047e36eae214546a";
      flake = false;
    };
  };

  outputs = { self, nixpkgs, lean-ui }:
    let
      systems = [ "aarch64-linux" "x86_64-linux" ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      packages = forAllSystems (system:
        let
          pkgs = import nixpkgs { inherit system; };
          folio-photos = pkgs.callPackage ./nix/package.nix { inherit lean-ui; };
        in
        {
          inherit folio-photos;
          folio-photosd = folio-photos;
          folio-photos-cli = folio-photos;
          default = folio-photos;
        }
      );

      overlays.default = final: _prev: {
        folio-photos = self.packages.${final.stdenv.hostPlatform.system}.folio-photos;
      };

      nixosModules.default = import ./nix/nixos-module.nix;
      homeManagerModules.default = import ./nix/hm-module.nix;

      devShells = forAllSystems (system:
        let
          pkgs = import nixpkgs { inherit system; };
        in
        {
          default = pkgs.mkShell {
            buildInputs = [
              pkgs.rustc
              pkgs.cargo
              pkgs.clang
              pkgs.lld
              pkgs.pkg-config
              pkgs.rclone
              pkgs.ffmpeg-headless
              pkgs.sqlite
              pkgs.libjpeg_turbo
              pkgs.wl-clipboard
              pkgs.wayland
              pkgs.libxkbcommon
              pkgs.vulkan-loader
              pkgs.vulkan-headers
              pkgs.harfbuzz
              pkgs.freetype
              pkgs.fontconfig
            ];
            CC = "clang";
            LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath [ pkgs.libjpeg_turbo pkgs.vulkan-loader ];
          };
        }
      );
    };
}
