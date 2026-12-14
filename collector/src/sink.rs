//! Writes rows from every worker's inspectors to three zstd-compressed TSV files.

use std::{
    fs::File,
    io::{BufWriter, Write},
    path::Path,
    sync::{
        mpsc::{sync_channel, SyncSender},
        OnceLock,
    },
    thread::JoinHandle,
};

pub const CALLS_HEADER: &str = "block_number\ttx_index\tframe_seq\tparent_seq\tdepth\ttx_origin\ttx_to\tcaller\tcode_address\tcall_kind\tvalue\tinput\tgas_forwarded\tgas_used\tstop\toutput\tsigner_warm";
pub const FRAMES_HEADER: &str = "block_number\ttx_index\tframe_seq\tparent_seq\tdepth\tcaller\taddress\tcode_address\tcode_hash\tcall_kind\tvalue\tgas_limit\tgas_left\tstop\tinput";
pub const LOGS_HEADER: &str = "block_number\ttx_index\tframe_seq\tlog_seq\ttopics\tdata";

/// Rows produced by one inspector, already formatted as TSV lines.
#[derive(Default)]
pub struct Batch {
    pub calls: String,
    pub frames: String,
    pub logs: String,
}

enum Msg {
    Rows(Batch),
    Done,
}

static SENDER: OnceLock<SyncSender<Msg>> = OnceLock::new();

pub fn send(batch: Batch) {
    if let Some(sender) = SENDER.get() {
        let _ = sender.send(Msg::Rows(batch));
    }
}

pub struct Writer {
    handle: JoinHandle<std::io::Result<()>>,
}

pub fn start(dir: &Path) -> eyre::Result<Writer> {
    std::fs::create_dir_all(dir)?;
    let stamp = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_secs();
    let open = |name: &str, header: &str| -> std::io::Result<_> {
        let file = File::create(dir.join(format!("{name}-{stamp}-{}.tsv.zst", std::process::id())))?;
        let mut enc = zstd::Encoder::new(BufWriter::new(file), 3)?;
        writeln!(enc, "{header}")?;
        Ok(enc)
    };
    let mut calls = open("calls", CALLS_HEADER)?;
    let mut frames = open("frames", FRAMES_HEADER)?;
    let mut logs = open("logs", LOGS_HEADER)?;

    let (tx, rx) = sync_channel::<Msg>(1024);
    SENDER.set(tx).map_err(|_| eyre::eyre!("sink already started"))?;
    let handle = std::thread::spawn(move || {
        while let Ok(Msg::Rows(batch)) = rx.recv() {
            calls.write_all(batch.calls.as_bytes())?;
            frames.write_all(batch.frames.as_bytes())?;
            logs.write_all(batch.logs.as_bytes())?;
        }
        calls.finish()?.flush()?;
        frames.finish()?.flush()?;
        logs.finish()?.flush()?;
        Ok(())
    });
    Ok(Writer { handle })
}

impl Writer {
    pub fn finish(self) -> eyre::Result<()> {
        SENDER.get().expect("started").send(Msg::Done)?;
        self.handle.join().map_err(|_| eyre::eyre!("writer thread panicked"))??;
        Ok(())
    }
}
