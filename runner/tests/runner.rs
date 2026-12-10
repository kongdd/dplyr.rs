use std::{
    fs,
    path::Path,
    process::{Command, Output},
};
use tempfile::tempdir;

fn run(dir: &Path, script: &str) -> Output {
    fs::write(dir.join("analysis.R"), script).unwrap();
    fs::write(dir.join("obs.csv"), include_str!("fixtures/obs.csv")).unwrap();
    Command::new(env!("CARGO_BIN_EXE_dplyr-run"))
        .arg("analysis.R")
        .current_dir(dir)
        .env("PATH", "")
        .env_remove("R_HOME")
        .output()
        .unwrap()
}

#[test]
fn ordinary_dplyr_script_runs_without_r_on_path() {
    let dir = tempdir().unwrap();
    let result = run(dir.path(), include_str!("fixtures/analysis.R"));
    assert!(result.status.success(), "{}", String::from_utf8_lossy(&result.stderr));
    let data = dplyr::fread(dir.path().join("out.csv")).unwrap().collect().unwrap();
    assert!(data.column("site").unwrap().str().unwrap().iter().eq([Some("A"), Some("B")]));
    assert!(data.column("Q_mean").unwrap().f64().unwrap().into_no_null_iter().eq([23., 19.5]));
    assert_eq!(data.height(), 2);
}

#[test]
fn magrittr_pipe_and_namespaced_io() {
    let dir = tempdir().unwrap();
    let result = run(
        dir.path(),
        r#"
        library(dplyr)
        readr::read_csv("obs.csv") %>%
            filter(!is.na(Q_obs), Q_obs > 15) %>%
            mutate(twice = Q_obs * 2) %>%
            select(site, twice) %>%
            rename(Q = twice) %>%
            readr::write_csv("out.csv")
    "#,
    );
    assert!(result.status.success(), "{}", String::from_utf8_lossy(&result.stderr));
    let csv = fs::read_to_string(dir.path().join("out.csv")).unwrap();
    assert!(csv.starts_with("site,Q\n"));
    assert_eq!(csv.lines().count(), 5);
}

#[test]
fn csv_writers_keep_their_respective_missing_value_defaults() {
    let dir = tempdir().unwrap();
    let result = run(
        dir.path(),
        r#"
        x <- data.table::fread("obs.csv")
        data.table::fwrite(x, "fwrite.csv")
        readr::write_csv(x, "write_csv.csv")
        "#,
    );
    assert!(result.status.success(), "{}", String::from_utf8_lossy(&result.stderr));
    let fwrite = fs::read_to_string(dir.path().join("fwrite.csv")).unwrap();
    let write_csv = fs::read_to_string(dir.path().join("write_csv.csv")).unwrap();
    assert!(fwrite.lines().any(|line| line == "A,"));
    assert!(write_csv.lines().any(|line| line == "A,NA"));
}

#[test]
fn unsupported_code_reports_its_location() {
    let dir = tempdir().unwrap();
    let result = run(dir.path(), "library(dplyr)\nx <- data.table::fread('obs.csv')\nx |> summarise(value = sum(Q_obs), .by = site)\n");
    assert!(!result.status.success());
    let error = String::from_utf8_lossy(&result.stderr);
    assert!(error.contains("analysis.R:3:"), "{error}");
    assert!(error.contains("unsupported named argument .by"), "{error}");
}

#[test]
fn an_invalid_assignment_fails_even_if_unused() {
    let dir = tempdir().unwrap();
    let result = run(
        dir.path(),
        "library(dplyr)\nx <- data.table::fread('obs.csv')\nbad <- x |> select(missing)\n",
    );
    assert!(!result.status.success());
    assert!(String::from_utf8_lossy(&result.stderr).contains("analysis.R:3:"));
}

#[test]
fn incomplete_r_is_not_executed() {
    let dir = tempdir().unwrap();
    let result = run(
        dir.path(),
        "x <- data.table::fread('obs.csv')\ndata.table::fwrite(x, 'out.csv')\nx |> filter(\n",
    );
    assert!(!result.status.success());
    assert!(String::from_utf8_lossy(&result.stderr).contains("invalid R syntax"));
    assert!(!dir.path().join("out.csv").exists());
}
