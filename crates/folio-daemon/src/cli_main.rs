use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;

use clap::Parser;

#[derive(Parser)]
#[command(
    name = "folio-photos-cli",
    about = "Lightweight Unix-socket RPC bridge for Folio Photos Lean 4 desktop client"
)]
struct Args {
    #[arg(long, env = "FOLIO_SOCKET")]
    socket: Option<PathBuf>,

    /// RPC method name (`status`, `library`, `render_photo`, `toggle_favorite`, `set_edit`, `add_tag`, `copy_to_clipboard`, `sync_now`, ...)
    method: String,

    /// Optional JSON object payload for `params`.
    #[arg(default_value = "{}")]
    params_json: String,
}

fn main() {
    let args = Args::parse();
    let sock = args.socket.unwrap_or_else(|| {
        let rt = std::env::var("XDG_RUNTIME_DIR").unwrap_or_else(|_| "/tmp".into());
        PathBuf::from(rt).join("folio-photosd.sock")
    });

    let params: serde_json::Value = match serde_json::from_str(&args.params_json) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("invalid JSON params: {e}");
            std::process::exit(2);
        }
    };

    let mut stream = match UnixStream::connect(&sock) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("cannot connect to {}: {e}", sock.display());
            std::process::exit(1);
        }
    };

    let req = serde_json::json!({
        "method": args.method,
        "params": params,
    });
    let line = format!("{req}\n");
    if let Err(e) = stream.write_all(line.as_bytes()) {
        eprintln!("write error: {e}");
        std::process::exit(1);
    }

    let mut reader = BufReader::new(stream);
    let mut resp = String::new();
    match reader.read_line(&mut resp) {
        Ok(0) => {
            eprintln!("empty response from folio-photosd");
            std::process::exit(1);
        }
        Ok(_) => print!("{resp}"),
        Err(e) => {
            eprintln!("read error: {e}");
            std::process::exit(1);
        }
    }
}
