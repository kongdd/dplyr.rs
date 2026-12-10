mod expr;
mod script;
mod syntax;

use std::{env, fs, path::Path, process::ExitCode};

const USAGE: &str = "Usage: dplyr-run analysis.R\nRun supported dplyr scripts without R. Paths in scripts are relative to the working directory.";

fn run() -> syntax::Result<()> {
    let mut args = env::args_os().skip(1);
    let path = args.next().ok_or(USAGE)?;
    if args.next().is_some() {
        return Err(USAGE.into());
    }
    if path == "--help" || path == "-h" {
        println!("{USAGE}");
        return Ok(());
    }
    let path = Path::new(&path);
    let src = fs::read_to_string(path).map_err(|err| format!("{}: {err}", path.display()))?;
    script::run(&src).map_err(|err| format!("{}:{err}", path.display()))
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("{err}");
            ExitCode::FAILURE
        }
    }
}
