//! The client behind `tools/szfriends-send` (its header has the usage). It connects to the Friends helper already
//! running for this user, never spawns one, says hello with no embedded helper (so it never asks for a handover),
//! reads the list, and with `--to` offers one file with `send_files`. It never sends `disable`. PROTOCOL.md
//! § Transport, § Handshake, § Intents, § Views `list`, § Devices (the You conversation).

use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use serde_json::{json, Value};
use szfriends_helper::client::{connect, AppInfo, ClientConnection, ConnectError};
use szfriends_helper::state::StateDir;

const USAGE: &str = "usage: szfriends-send <file> [--to <friend name | \"my devices\">] [--dry-run]";
/// How long a dry run may take in all; a send also waits for the file to be snapshotted and offered.
const DRY_RUN_PATIENCE: Duration = Duration::from_secs(15);
const SEND_PATIENCE: Duration = Duration::from_secs(180);

struct Args {
    file: Option<PathBuf>,
    to: Option<String>,
    dry_run: bool,
}

fn parse_args() -> Result<Args, String> {
    let mut args = Args { file: None, to: None, dry_run: false };
    let mut it = std::env::args().skip(1);
    while let Some(arg) = it.next() {
        match arg.as_str() {
            "--dry-run" | "-n" => args.dry_run = true,
            "--to" => args.to = Some(it.next().ok_or("--to needs a name")?),
            "-h" | "--help" => return Err(String::new()),
            other if other.starts_with("--to=") => args.to = Some(other["--to=".len()..].to_owned()),
            other if other.starts_with('-') => return Err(format!("unknown option {other}")),
            other if args.file.is_none() => args.file = Some(PathBuf::from(other)),
            other => return Err(format!("one file only ({other})")),
        }
    }
    Ok(args)
}

/// Fails with the message to print and the exit status.
struct Failure(String, u8);

fn fail<T>(message: impl Into<String>, status: u8) -> Result<T, Failure> {
    Err(Failure(message.into(), status))
}

fn main() -> ExitCode {
    let args = match parse_args() {
        Ok(args) => args,
        Err(message) => {
            if !message.is_empty() {
                eprintln!("szfriends-send: {message}");
            }
            eprintln!("{USAGE}");
            return ExitCode::from(2);
        }
    };
    match run(args) {
        Ok(()) => ExitCode::SUCCESS,
        Err(Failure(message, status)) => {
            eprintln!("szfriends-send: {message}");
            ExitCode::from(status)
        }
    }
}

fn run(args: Args) -> Result<(), Failure> {
    let sending = !args.dry_run && args.to.is_some();
    let file = match (&args.file, sending) {
        (Some(file), true) => Some(checked_file(file)?),
        (None, true) => return fail("name the file to send", 2),
        _ => None,
    };

    // The person's own Friends home, whatever the environment says: a team-signed client ignores the override.
    let Some(state) = StateDir::platform() else { return fail("cannot find the Friends folder for this user", 1) };
    let mut session = match connect(&state) {
        Ok(connection) => Session::new(connection, if sending { SEND_PATIENCE } else { DRY_RUN_PATIENCE }),
        Err(ConnectError::NoHelper) => {
            return fail("Friends isn't running on this Mac: open Shenzhen Files or ShenzhenPDF, then try again", 3)
        }
        Err(ConnectError::Refused(code)) => return fail(format!("the Friends helper was refused ({code})"), 4),
        Err(ConnectError::Io(error)) => return fail(format!("cannot reach the Friends helper: {error}"), 4),
    };
    let result = session.converse(file.as_deref(), args.to.as_deref(), sending);
    session.finish();
    result
}

fn checked_file(file: &Path) -> Result<PathBuf, Failure> {
    let Ok(path) = std::fs::canonicalize(file) else { return fail(format!("no such file: {}", file.display()), 2) };
    if !path.is_file() {
        return fail(format!("not a file: {}", path.display()), 2);
    }
    Ok(path)
}

struct Session {
    connection: ClientConnection,
    next_id: u64,
    done: Arc<AtomicBool>,
    timed_out: Arc<AtomicBool>,
    subscriptions: Vec<String>,
}

impl Session {
    /// Starts a watchdog that closes the connection once `patience` runs out, so no read waits forever (a helper
    /// that refuses this client's signature closes the connection without a word, but one that hangs would not).
    fn new(connection: ClientConnection, patience: Duration) -> Self {
        let (done, timed_out) = (Arc::new(AtomicBool::new(false)), Arc::new(AtomicBool::new(false)));
        let (stream, flags) = (connection.stream(), (done.clone(), timed_out.clone()));
        std::thread::spawn(move || {
            std::thread::sleep(patience);
            if !flags.0.load(Ordering::SeqCst) {
                flags.1.store(true, Ordering::SeqCst);
                stream.close();
            }
        });
        Self { connection, next_id: 1, done, timed_out, subscriptions: Vec::new() }
    }

    fn converse(&mut self, file: Option<&Path>, to: Option<&str>, sending: bool) -> Result<(), Failure> {
        let welcome = self.hello()?;
        let helper = &welcome["helper"];
        println!(
            "Connected to the Friends helper {} (build {}), protocol {}.{}",
            helper["version"].as_str().unwrap_or("?"),
            helper["build_number"],
            welcome["protocol"]["major"],
            welcome["protocol"]["minor"]
        );
        let capabilities = welcome["capabilities"].as_array().cloned().unwrap_or_default();
        let has = |name: &str| capabilities.iter().any(|c| c == name);

        let (reply, snapshots) = self.request(json!({"type": "subscribe", "view": "list"}))?;
        let subscription = reply["result"]["subscription"].as_str().unwrap_or_default().to_owned();
        self.subscriptions.push(subscription.clone());
        let Some(list) = snapshots.iter().rev().find(|s| s["subscription"] == subscription.as_str()) else {
            return fail("the helper sent no list", 1);
        };
        let rows = list["data"]["rows"].as_array().cloned().unwrap_or_default();
        print_rows(&rows);
        let Some(to) = to else { return Ok(()) };
        let row = pick(&rows, to)?;
        let name = row["title"].as_str().unwrap_or("?");
        if row["drop_label"].is_null() {
            let why = row["drop_refusal"].as_str().unwrap_or("this conversation does not take files");
            return fail(format!("cannot send to {name}: {why}"), 5);
        }
        let Some(file) = file.filter(|_| sending) else {
            println!("Dry run: would send to {name}; nothing was sent.");
            return Ok(());
        };
        let conversation = row["conversation_id"].as_str().unwrap_or_default().to_owned();
        let display_name = file.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        let (reply, _) = self.request(json!({
            "type": "send_files", "conversation_id": conversation, "client_token": client_token(),
            "files": [{"path": file.to_string_lossy(), "display_name": display_name, "revision": null}],
        }))?;
        let transfers: Vec<String> = reply["result"]["transfer_ids"]
            .as_array()
            .map(|ids| ids.iter().filter_map(|id| id.as_str().map(str::to_owned)).collect())
            .unwrap_or_default();
        println!("Offered {display_name} to {name} (transfer {}).", transfers.join(", "));
        if has("conversation.preview") {
            self.report_transfers(&conversation, &transfers)?;
        }
        Ok(())
    }

    fn hello(&mut self) -> Result<Value, Failure> {
        let app = AppInfo {
            app_id: "com.intuition.szfriends-send".into(),
            app_name: "szfriends-send".into(),
            app_version: env!("CARGO_PKG_VERSION").into(),
            toolkit: "none".into(),
            reveal_in: "Finder".into(),
            capabilities: vec!["send.files".into()],
            open_formats: Vec::new(),
            locale: "en".into(),
            url_scheme: None,
        };
        let answer = match self.connection.hello(&app, None) {
            Ok(answer) => answer,
            Err(_) if self.timed_out.load(Ordering::SeqCst) => return fail("the helper did not answer hello", 4),
            Err(_) => {
                return fail(
                    "the helper closed the connection without answering: it does not accept this program's \
                     signature (see helper.log in the Friends folder)",
                    4,
                )
            }
        };
        self.next_id = 2;
        if answer["type"] != "welcome" {
            return fail(format!("the helper refused hello: {}", answer["error"]), 4);
        }
        Ok(answer)
    }

    /// Sends one intent and reads until its reply, returning the reply and the snapshots that came first.
    fn request(&mut self, mut intent: Value) -> Result<(Value, Vec<Value>), Failure> {
        let id = self.next_id.to_string();
        self.next_id += 1;
        intent["id"] = json!(id);
        if self.connection.send(&intent).is_err() {
            return fail("the connection to the helper closed", 1);
        }
        let mut snapshots = Vec::new();
        loop {
            let frame = match self.connection.next_frame() {
                Ok(Some(frame)) => frame,
                _ if self.timed_out.load(Ordering::SeqCst) => return fail("the helper did not answer in time", 1),
                _ => return fail("the connection to the helper closed", 1),
            };
            match frame["type"].as_str() {
                Some("snapshot") => snapshots.push(frame),
                Some("reply") if frame["re"] == id.as_str() => {
                    if frame["ok"] == true {
                        return Ok((frame, snapshots));
                    }
                    let error = &frame["error"];
                    let message = error["message"].as_str().unwrap_or("");
                    return fail(format!("{} failed: {} {message}", intent["type"], error["code"]), 1);
                }
                Some("goodbye") => return fail(format!("the helper said goodbye ({})", frame["reason"]), 1),
                _ => {}
            }
        }
    }

    /// Prints each transfer's state as the conversation shows it, from a preview (which marks nothing read).
    fn report_transfers(&mut self, conversation: &str, transfers: &[String]) -> Result<(), Failure> {
        let subscribe = json!({"type": "subscribe", "view": "conversation_preview",
                               "params": {"conversation_id": conversation}});
        let (reply, snapshots) = self.request(subscribe)?;
        let subscription = reply["result"]["subscription"].as_str().unwrap_or_default().to_owned();
        self.subscriptions.push(subscription.clone());
        let Some(preview) = snapshots.iter().rev().find(|s| s["subscription"] == subscription.as_str()) else {
            return Ok(());
        };
        let items = preview["data"]["items"].as_array().cloned().unwrap_or_default();
        for item in items.iter().filter(|i| transfers.iter().any(|t| i["transfer_id"] == t.as_str())) {
            println!("  {}: {} ({})", item["file"]["name"].as_str().unwrap_or("?"),
                     item["state"].as_str().unwrap_or("?"), item["status_label"].as_str().unwrap_or(""));
        }
        Ok(())
    }

    /// Unsubscribes and closes: the helper keeps what was offered and goes on sending it.
    fn finish(mut self) {
        for subscription in std::mem::take(&mut self.subscriptions) {
            if self.timed_out.load(Ordering::SeqCst) {
                break;
            }
            let _ = self.request(json!({"type": "unsubscribe", "subscription": subscription}));
        }
        self.done.store(true, Ordering::SeqCst);
        self.connection.close();
    }
}

fn is_you(row: &Value) -> bool {
    row["kind"] == "you" || row["conversation_id"] == "you"
}

fn print_rows(rows: &[Value]) {
    println!("{} conversations:", rows.len());
    for row in rows {
        let title = row["title"].as_str().unwrap_or("?");
        let mut notes = Vec::new();
        if is_you(row) {
            notes.push("your own devices: --to \"my devices\"".to_owned());
        }
        if row["drop_label"].is_null() {
            notes.push(row["drop_refusal"].as_str().unwrap_or("takes no files").to_owned());
        }
        let notes = if notes.is_empty() { String::new() } else { format!("  ({})", notes.join("; ")) };
        println!("  {title}{notes}");
    }
}

/// The row `to` names: "my devices" (or "you", "me") is the You conversation; otherwise a friend's display name,
/// matched whole and case-insensitively. No match or several matches is an error that lists the choices.
fn pick<'a>(rows: &'a [Value], to: &str) -> Result<&'a Value, Failure> {
    let wanted = to.trim().to_lowercase();
    let matches: Vec<&Value> = if ["my devices", "you", "me"].contains(&wanted.as_str()) {
        rows.iter().filter(|row| is_you(row)).collect()
    } else {
        rows.iter()
            .filter(|row| !is_you(row) && row["title"].as_str().is_some_and(|t| t.to_lowercase() == wanted))
            .collect()
    };
    match matches.as_slice() {
        [row] => Ok(row),
        [] => fail(format!("nobody called \"{to}\" in Friends; choose one of the names above"), 5),
        _ => fail(format!("several conversations are called \"{to}\"; nothing was sent"), 5),
    }
}

/// 32 random hex characters from the system's generator: a fresh token per run (PROTOCOL.md § Intents, idempotency).
fn client_token() -> String {
    let mut bytes = [0u8; 16];
    if let Ok(mut random) = std::fs::File::open("/dev/urandom") {
        let _ = std::io::Read::read_exact(&mut random, &mut bytes);
    }
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_nanos());
    bytes[..8].iter_mut().zip(nanos.to_le_bytes()).for_each(|(b, n)| *b ^= n);
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
