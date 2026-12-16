//! SLOP: AI-owned, see README.md

use std::process::ExitCode;

use clap::Parser;

fn main() -> ExitCode {
    let cli = match fleet::cli::Cli::try_parse() {
        Ok(cli) => cli,
        Err(e) => {
            // usage errors exit with 3, like the rest of the CLI's own errors
            let code = if e.use_stderr() { 3 } else { 0 };
            e.print().ok();
            return ExitCode::from(code);
        }
    };
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("a runtime");
    ExitCode::from(runtime.block_on(fleet::cli::run(cli.cmd)))
}
