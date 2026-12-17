mod b2;
mod cache;
#[cfg(test)]
mod e2e_tests;
mod hub;
mod ingest;
mod ipc;
mod sync;
mod vault;

use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use clap::{Parser, Subcommand};
use folio_core::crdt::HlcClock;
use folio_core::media::materialize_edited_jpeg;
use folio_core::{Catalog, PhotoSource};

use crate::b2::B2Client;
use crate::cache::MediaStore;
use crate::hub::{HubState, serve_hub};
use crate::ingest::{index_all_b2_prefixes, index_b2_prefix, ingest_directory, ingest_takeout};
use crate::ipc::{DaemonCtx, serve_unix};
use crate::sync::sync_all;
use crate::vault::reconcile_favorites_vault;

#[derive(Parser)]
#[command(
    name = "folio-photosd",
    about = "Folio Photos daemon, dgx-spark lean-mesh sync hub & Backblaze B2 indexer"
)]
struct Args {
    #[arg(long, env = "FOLIO_DATA_DIR")]
    data_dir: Option<PathBuf>,

    #[arg(long, env = "FOLIO_CACHE_DIR")]
    cache_dir: Option<PathBuf>,

    #[arg(long, env = "FOLIO_DEVICE_ID")]
    device_id: Option<String>,

    #[arg(long, env = "FOLIO_HUB_URL")]
    hub_url: Option<String>,

    #[arg(long, env = "FOLIO_B2_REMOTE")]
    b2_remote: Option<String>,

    #[arg(long, env = "FOLIO_PIN_ORIGINALS", default_value_t = false)]
    pin_originals: bool,

    #[command(subcommand)]
    cmd: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Run the local desktop Unix-socket IPC daemon (used by Lean 4 Folio Photos).
    Daemon {
        #[arg(long, env = "FOLIO_SOCKET")]
        socket: Option<PathBuf>,
    },
    /// Run the always-on dgx-spark HTTP sync & tile hub over lean-mesh.
    Hub {
        #[arg(long, default_value = "0.0.0.0:8742")]
        listen: SocketAddr,
    },
    /// Non-destructively index existing Backblaze B2 prefixes (`pictures/fuji`, `pictures/canon`).
    IndexB2 {
        #[arg(long, default_value = "pictures/fuji")]
        prefix: String,
        #[arg(long, default_value = "fuji")]
        source: String,
        #[arg(long, default_value_t = false)]
        build_derivs: bool,
        #[arg(long, default_value_t = false)]
        dry_run: bool,
    },
    /// Ingest a local directory (Fuji folder, icloudpd staging dir, or local archive).
    ImportDir {
        path: PathBuf,
        #[arg(long, default_value = "local")]
        source: String,
        #[arg(long, default_value_t = false)]
        dry_run: bool,
    },
    /// Ingest a Google Photos Takeout export directory with JSON sidecars.
    ImportTakeout {
        path: PathBuf,
        #[arg(long, default_value_t = false)]
        dry_run: bool,
    },
    /// Sync CRDT ops with dgx-spark (or B2 fallback) & reconcile local Favorites Vault.
    Sync,
    /// Export a compressed SQLite catalog snapshot to Backblaze B2.
    SnapshotB2,
    /// Materialize a photo's non-destructive edits losslessly to a target JPEG path.
    Export {
        sha256: String,
        #[arg(long)]
        out: PathBuf,
    },
}

fn default_data_dir() -> PathBuf {
    if let Ok(xdg) = std::env::var("XDG_DATA_HOME") {
        PathBuf::from(xdg).join("folio-photos")
    } else if let Ok(home) = std::env::var("HOME") {
        PathBuf::from(home).join(".local/share/folio-photos")
    } else {
        PathBuf::from("/tmp/folio-photos-data")
    }
}

fn default_cache_dir() -> PathBuf {
    if let Ok(xdg) = std::env::var("XDG_CACHE_HOME") {
        PathBuf::from(xdg).join("folio-photos")
    } else if let Ok(home) = std::env::var("HOME") {
        PathBuf::from(home).join(".cache/folio-photos")
    } else {
        PathBuf::from("/tmp/folio-photos-cache")
    }
}

fn default_runtime_dir() -> PathBuf {
    if let Ok(rt) = std::env::var("XDG_RUNTIME_DIR") {
        PathBuf::from(rt)
    } else {
        PathBuf::from("/tmp")
    }
}

fn default_device_id() -> String {
    std::fs::read_to_string("/etc/hostname")
        .map(|s| s.trim().to_string())
        .ok()
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "linux-desktop".to_string())
}

#[tokio::main]
async fn main() {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "folio_daemon=info".into()),
        )
        .init();

    let args = Args::parse();
    let data_dir = args.data_dir.unwrap_or_else(default_data_dir);
    let cache_dir = args.cache_dir.unwrap_or_else(default_cache_dir);
    let runtime_dir = default_runtime_dir();
    let device_id = args.device_id.unwrap_or_else(default_device_id);
    let vault_dir = data_dir.join("favorites");
    let db_path = data_dir.join("catalog.db");
    let rgba_dir = runtime_dir.join("folio-photos-rgba");

    let catalog = Catalog::open(&db_path).expect("failed to open folio-photos SQLite catalog");
    let latest_hlc = catalog.latest_hlc().unwrap_or_else(|_| folio_core::Hlc::zero());
    let store = MediaStore::new(&cache_dir, &rgba_dir);
    let b2 = args
        .b2_remote
        .as_deref()
        .filter(|s| !s.trim().is_empty())
        .and_then(|r| B2Client::new(r).ok());

    match args.cmd {
        Command::Daemon { socket } => {
            let sock = socket.unwrap_or_else(|| runtime_dir.join("folio-photosd.sock"));
            let store = store.with_hub_url(args.hub_url.clone());
            let ctx = DaemonCtx {
                catalog: Arc::new(Mutex::new(catalog)),
                ephemeral_assets: Arc::new(Mutex::new(std::collections::HashMap::new())),
                clock: Arc::new(Mutex::new(HlcClock::with_state(&device_id, &latest_hlc))),
                store,
                vault_dir,
                device_id,
                hub_url: args.hub_url,
                b2,
                pin_originals_default: args.pin_originals,
            };
            if let Err(e) = serve_unix(sock, ctx).await {
                eprintln!("daemon error: {e}");
                std::process::exit(1);
            }
        }
        Command::Hub { listen } => {
            let state = HubState::new(
                Arc::new(Mutex::new(catalog)),
                store,
                b2,
                device_id,
                cache_dir.join("hub-tmp"),
            );
            if let Err(e) = serve_hub(listen, state).await {
                eprintln!("hub error: {e}");
                std::process::exit(1);
            }
        }
        Command::IndexB2 {
            prefix,
            source,
            build_derivs,
            dry_run,
        } => {
            let Some(b2_client) = b2.as_ref() else {
                eprintln!("error: set --b2-remote or FOLIO_B2_REMOTE (e.g. b2:th0rgal-archives)");
                std::process::exit(2);
            };
            let res = if prefix == "all" {
                index_all_b2_prefixes(&catalog, &store, b2_client, build_derivs, dry_run)
            } else {
                let src = PhotoSource::from_str_loose(&source);
                index_b2_prefix(&catalog, &store, b2_client, &prefix, src, build_derivs, dry_run)
            };
            match res {
                Ok(sum) => println!("{}", serde_json::to_string_pretty(&sum).unwrap()),
                Err(e) => {
                    eprintln!("index-b2 error: {e}");
                    std::process::exit(1);
                }
            }
        }
        Command::ImportDir {
            path,
            source,
            dry_run,
        } => {
            let src = PhotoSource::from_str_loose(&source);
            match ingest_directory(&catalog, &store, &path, src, b2.as_ref(), &device_id, dry_run) {
                Ok(sum) => {
                    let _ = reconcile_favorites_vault(
                        &catalog,
                        &store,
                        &vault_dir,
                        b2.as_ref(),
                        args.pin_originals,
                    );
                    println!("{}", serde_json::to_string_pretty(&sum).unwrap());
                }
                Err(e) => {
                    eprintln!("import-dir error: {e}");
                    std::process::exit(1);
                }
            }
        }
        Command::ImportTakeout { path, dry_run } => {
            match ingest_takeout(&catalog, &store, &path, b2.as_ref(), &device_id, dry_run) {
                Ok(sum) => {
                    let _ = reconcile_favorites_vault(
                        &catalog,
                        &store,
                        &vault_dir,
                        b2.as_ref(),
                        args.pin_originals,
                    );
                    println!("{}", serde_json::to_string_pretty(&sum).unwrap());
                }
                Err(e) => {
                    eprintln!("import-takeout error: {e}");
                    std::process::exit(1);
                }
            }
        }
        Command::Sync => {
            let store = store.with_hub_url(args.hub_url.clone());
            match sync_all(
                Arc::new(Mutex::new(catalog)),
                &store,
                &vault_dir,
                &device_id,
                args.hub_url.as_deref(),
                b2.as_ref(),
                args.pin_originals,
            )
            .await
            {
                Ok(report) => println!("{}", serde_json::to_string_pretty(&report).unwrap()),
                Err(e) => {
                    eprintln!("sync error: {e}");
                    std::process::exit(1);
                }
            }
        }
        Command::SnapshotB2 => {
            let Some(b2_client) = b2.as_ref() else {
                eprintln!("error: set --b2-remote or FOLIO_B2_REMOTE");
                std::process::exit(2);
            };
            match b2_client.upload_snapshot(&catalog, &cache_dir.join("snap-tmp")) {
                Ok(bytes) => println!(r#"{{"ok":true,"snapshot_bytes":{bytes}}}"#),
                Err(e) => {
                    eprintln!("snapshot-b2 error: {e}");
                    std::process::exit(1);
                }
            }
        }
        Command::Export { sha256, out } => {
            let store = store.with_hub_url(args.hub_url.clone());
            let Some(asset) = catalog.get_asset(&sha256).ok().flatten() else {
                eprintln!("asset not found: {sha256}");
                std::process::exit(1);
            };
            let edit = catalog.load_edit_state(&sha256).unwrap_or_default();
            let Some(raw) = store
                .load_original_bytes(&asset, b2.as_ref())
                .or_else(|| store.load_tier1_bytes(&asset.sha256, b2.as_ref()))
            else {
                eprintln!("media bytes unavailable for {sha256}");
                std::process::exit(1);
            };
            match materialize_edited_jpeg(&raw, &edit, None) {
                Ok(jpeg) => {
                    std::fs::write(&out, &jpeg).expect("write exported JPEG");
                    println!(r#"{{"ok":true,"bytes":{},"out":{:?}}}"#, jpeg.len(), out);
                }
                Err(e) => {
                    eprintln!("export error: {e}");
                    std::process::exit(1);
                }
            }
        }
    }
}
