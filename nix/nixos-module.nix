{ config, lib, pkgs, ... }:

let
  cfg = config.services.folio-photos-hub;
in
{
  options.services.folio-photos-hub = {
    enable = lib.mkEnableOption "Folio Photos always-on hub (dgx-spark over lean-mesh)";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.folio-photos;
      description = "Folio Photos package providing folio-photosd.";
    };
    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0:8742";
      description = "Address and port for the lean-mesh HTTP hub.";
    };
    b2Remote = lib.mkOption {
      type = lib.types.str;
      default = "b2:th0rgal-archives";
      description = "Canonical Backblaze B2 rclone remote.";
    };
    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/folio-photos";
    };
    cacheDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/cache/folio-photos";
    };
    user = lib.mkOption {
      type = lib.types.str;
      default = "thomas";
    };
    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional secret env file with RCLONE_CONFIG_B2_* credentials.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.folio-photos-hub = {
      description = "Folio Photos Hub (dgx-spark -> Backblaze B2)";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "simple";
        User = cfg.user;
        StateDirectory = "folio-photos";
        CacheDirectory = "folio-photos";
        Environment = [
          "FOLIO_DATA_DIR=${cfg.dataDir}"
          "FOLIO_CACHE_DIR=${cfg.cacheDir}"
          "FOLIO_B2_REMOTE=${cfg.b2Remote}"
          "FOLIO_DEVICE_ID=${config.networking.hostName}"
        ];
        EnvironmentFile = lib.optional (cfg.environmentFile != null) cfg.environmentFile;
        ExecStart = "${cfg.package}/bin/folio-photosd hub --listen ${cfg.listenAddress}";
        Restart = "on-failure";
        RestartSec = "5s";
      };
    };
  };
}
