use anyhow::{Context, Result, ensure};
use clap::Subcommand;
use std::{
    os::unix::fs::{DirBuilderExt, OpenOptionsExt},
    path::{Path, PathBuf},
    process::Command,
};

const LABEL: &str = "io.barbar.Barbar";

#[derive(Subcommand)]
pub enum Action {
    Install,
    Uninstall,
    Status,
}

fn xml(value: &str) -> String {
    value
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

fn plist(
    executable: &Path,
    config: Option<&Path>,
    log: &Path,
    xdg: Option<&str>,
) -> Result<String> {
    let executable = xml(executable
        .to_str()
        .context("executable path is not UTF-8")?);
    let config = config
        .map(|path| path.to_str().context("config path is not UTF-8").map(xml))
        .transpose()?;
    let args = config
        .map(|path| format!("<string>--config</string><string>{path}</string>"))
        .unwrap_or_default();
    let environment = xdg.map(|value| format!("<key>EnvironmentVariables</key><dict><key>XDG_CONFIG_HOME</key><string>{}</string></dict>", xml(value))).unwrap_or_default();
    let log = xml(log.to_str().context("log path is not UTF-8")?);
    Ok(format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>{LABEL}</string>
<key>ProgramArguments</key><array><string>{executable}</string>{args}<string>run</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
<key>ThrottleInterval</key><integer>10</integer>
<key>StandardOutPath</key><string>{log}</string>
<key>StandardErrorPath</key><string>{log}</string>
{environment}
</dict></plist>
"#
    ))
}

pub fn run(action: Action, config: Option<PathBuf>) -> Result<()> {
    ensure!(cfg!(target_os = "macos"), "login services require macOS");
    let home = PathBuf::from(std::env::var_os("HOME").context("HOME is not set")?);
    let file = home
        .join("Library/LaunchAgents")
        .join(format!("{LABEL}.plist"));
    let domain = format!("gui/{}", unsafe { libc::geteuid() });
    let target = format!("{domain}/{LABEL}");
    match action {
        Action::Status => {
            let result = Command::new("/bin/launchctl")
                .args(["print", &target])
                .output()?;
            if result.status.success() {
                print!("{}", String::from_utf8_lossy(&result.stdout));
            } else {
                println!("Barbar login service is not loaded");
            }
        }
        Action::Install => {
            ensure!(
                !file.try_exists()?,
                "login service already installed; uninstall it before replacing it"
            );
            let executable = std::env::current_exe()?.canonicalize()?;
            let config = config.map(std::fs::canonicalize).transpose()?;
            std::fs::create_dir_all(file.parent().unwrap())?;
            let directory = home.join("Library/Logs/Barbar");
            let mut builder = std::fs::DirBuilder::new();
            builder.recursive(true).mode(0o700).create(&directory)?;
            let log = directory.join("barbar.log");
            std::fs::OpenOptions::new()
                .create(true)
                .append(true)
                .mode(0o600)
                .open(&log)?;
            let contents = plist(
                &executable,
                config.as_deref(),
                &log,
                std::env::var("XDG_CONFIG_HOME").ok().as_deref(),
            )?;
            use std::io::Write;
            let mut output = std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o644)
                .open(&file)?;
            output.write_all(contents.as_bytes())?;
            let result = Command::new("/bin/launchctl")
                .arg("bootstrap")
                .arg(&domain)
                .arg(&file)
                .output();
            match result {
                Ok(output) if output.status.success() => println!("Barbar will start at login"),
                result => {
                    let _ = std::fs::remove_file(&file);
                    anyhow::bail!("could not load login service: {result:?}");
                }
            }
        }
        Action::Uninstall => {
            let loaded = Command::new("/bin/launchctl")
                .args(["print", &target])
                .output()?
                .status
                .success();
            if loaded {
                let result = Command::new("/bin/launchctl")
                    .args(["bootout", &target])
                    .output()?;
                ensure!(
                    result.status.success(),
                    "could not stop login service: {}",
                    String::from_utf8_lossy(&result.stderr)
                );
            }
            if file.try_exists()? {
                std::fs::remove_file(&file)?;
            }
            println!("Barbar login service removed");
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn launch_agent_preserves_arguments_and_escapes_xml() {
        let value = plist(
            Path::new("/Applications/Barbar & <test>.app/barbar"),
            Some(Path::new("/tmp/my config.toml")),
            Path::new("/tmp/log"),
            Some("/tmp/config & stuff"),
        )
        .unwrap();
        assert!(value.contains("Barbar &amp; &lt;test&gt;.app/barbar"));
        assert!(value.contains("<string>--config</string><string>/tmp/my config.toml</string>"));
        assert!(value.contains("/tmp/config &amp; stuff"));
        assert!(value.contains("<key>SuccessfulExit</key><false/>"));
        assert!(
            !plist(Path::new("/barbar"), None, Path::new("/log"), None)
                .unwrap()
                .contains("--config")
        );
    }
}
