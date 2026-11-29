{ config, lib, pkgs, ... }:

let
  cfg = config.programs.folio-photos;
in
{
  options.programs.folio-photos = {
    enable = lib.mkEnableOption "Folio Photos desktop client & local daemon";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.folio-photos;
    };
    hubUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://10.88.50.30:8742";
      description = "dgx-spark hub URL over personal lean-mesh (wg-homemesh0).";
    };
    b2Remote = lib.mkOption {
      type = lib.types.str;
      default = "b2:th0rgal-archives";
    };
    pinOriginals = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Pin full Tier-2 originals instead of Tier-1 2048px renders in the local Favorites Vault.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ cfg.package ];

    systemd.user.services.folio-photosd = {
      Unit = {
        Description = "Folio Photos Local Daemon (SQLite WAL + libturbojpeg + Favorites Vault)";
        After = [ "graphical-session.target" ];
      };
      Service = {
        Environment = [
          "FOLIO_HUB_URL=${cfg.hubUrl}"
          "FOLIO_B2_REMOTE=${cfg.b2Remote}"
          "FOLIO_PIN_ORIGINALS=${lib.boolToString cfg.pinOriginals}"
        ];
        ExecStart = "${cfg.package}/bin/folio-photosd daemon";
        Restart = "on-failure";
        RestartSec = "3s";
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };
  };
}
