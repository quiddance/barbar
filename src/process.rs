use crate::state::State;
use anyhow::{Result, bail, ensure};
use serde_json::json;
use std::{process::Stdio, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, BufReader},
    process::{Child, Command},
};

const OUTPUT_LIMIT: u64 = 1024 * 1024;

struct Process(Child);

impl Drop for Process {
    fn drop(&mut self) {
        if let Some(id) = self.0.id() {
            // Kill the process group too: a timed-out shell may have spawned children.
            unsafe {
                libc::kill(-(id as i32), libc::SIGKILL);
            }
        }
    }
}

pub fn search_path() -> Result<std::ffi::OsString> {
    let inherited =
        std::env::var_os("PATH").unwrap_or_else(|| "/usr/bin:/bin:/usr/sbin:/sbin".into());
    let path = std::env::join_paths(std::env::split_paths(&inherited).chain([
        std::path::PathBuf::from("/opt/homebrew/bin"),
        std::path::PathBuf::from("/usr/local/bin"),
    ]))?;
    Ok(path)
}

fn spawn(args: &[String]) -> Result<Process> {
    ensure!(
        !args.is_empty() && !args[0].is_empty(),
        "command requires an executable"
    );
    let path = search_path()?;
    Ok(Process(
        Command::new(&args[0])
            .args(&args[1..])
            .env("PATH", path)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .process_group(0)
            .kill_on_drop(true)
            .spawn()?,
    ))
}

pub async fn exec(args: Vec<String>, timeout_ms: u64) -> Result<String> {
    ensure!(
        (1..=60_000).contains(&timeout_ms),
        "timeout must be 1..60000ms"
    );
    let mut child = spawn(&args)?;
    let stdout = child.0.stdout.take().unwrap();
    let stderr = child.0.stderr.take().unwrap();
    let work = async {
        let (out, err) = tokio::try_join!(read_output(stdout), read_output(stderr))?;
        let status = child.0.wait().await?;
        ensure!(
            status.success(),
            "command exited {status}: {}",
            String::from_utf8_lossy(&err)
        );
        Ok(String::from_utf8(out)?)
    };
    tokio::time::timeout(Duration::from_millis(timeout_ms), work)
        .await
        .map_err(|_| anyhow::anyhow!("command timed out after {timeout_ms}ms"))?
}

async fn read_output(reader: impl tokio::io::AsyncRead + Unpin) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    reader
        .take(OUTPUT_LIMIT + 1)
        .read_to_end(&mut bytes)
        .await?;
    ensure!(
        bytes.len() as u64 <= OUTPUT_LIMIT,
        "command output exceeded 1MiB"
    );
    Ok(bytes)
}

pub async fn watch(args: Vec<String>, event: String, state: State) {
    let mut retry = 1;
    loop {
        let result = stream(&args, &event, &state).await;
        state.emit(
            format!("{event}.status"),
            json!({"connected":false, "error":result.err().map(|e| e.to_string())}),
        );
        tokio::time::sleep(Duration::from_secs(retry)).await;
        retry = (retry * 2).min(30);
    }
}

async fn stream(args: &[String], event: &str, state: &State) -> Result<()> {
    let mut child = spawn(args)?;
    let mut reader = BufReader::new(child.0.stdout.take().unwrap());
    // Drain stderr independently so a noisy child cannot deadlock its stdout stream.
    let mut stderr = child.0.stderr.take().unwrap();
    let drain = async {
        tokio::io::copy(&mut stderr, &mut tokio::io::sink()).await?;
        Ok::<_, anyhow::Error>(())
    };
    let lines = async {
        state.emit(format!("{event}.status"), json!({"connected":true}));
        loop {
            let mut line = Vec::new();
            let n = (&mut reader)
                .take(65537)
                .read_until(b'\n', &mut line)
                .await?;
            ensure!(n <= 65536, "stream line exceeded 64KiB");
            if n == 0 {
                bail!("event stream ended");
            }
            let line = String::from_utf8(line)?;
            state.emit(event, json!({"line":line.trim_end()}));
        }
    };
    tokio::try_join!(lines, drain).map(|_: ((), ())| ())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn runs_without_shell_interpolation_and_bounds_execution() {
        let output = exec(
            vec![
                "/usr/bin/printf".into(),
                "%s".into(),
                "$(exit 9); hello".into(),
            ],
            1000,
        )
        .await
        .unwrap();
        assert_eq!(output, "$(exit 9); hello");
        assert!(exec(vec!["/usr/bin/false".into()], 1000).await.is_err());
        assert!(
            exec(vec!["/bin/sleep".into(), "5".into()], 20)
                .await
                .unwrap_err()
                .to_string()
                .contains("timed out")
        );
        assert!(
            exec(vec!["/usr/bin/yes".into()], 1000)
                .await
                .unwrap_err()
                .to_string()
                .contains("output exceeded")
        );
    }
}
