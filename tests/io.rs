use dplyr::{
    CsvReadOptions, NullValues, PolarsResult, R, auto_read, auto_write, data_table, fread, fwrite,
    read_csv_with, write_csv_with,
};
use std::fs;
use tempfile::tempdir;

#[test]
fn csv_round_trip() -> PolarsResult<()> {
    let dir = tempdir()?;
    let path = dir.path().join("data.csv");
    let d = data_table!(site = ["A,1", "北站"], flow = [Some(1.5), None])?;
    fwrite(d, &path)?;
    assert!(fs::read_to_string(&path)?.starts_with("site,flow\n"));

    let result = R! {fread(&path)? |> mutate(flow2 = flow * 2) |> collect()}?;
    assert_eq!(result.column("site")?.str()?.get(0), Some("A,1"));
    assert_eq!(result.column("site")?.str()?.get(1), Some("北站"));
    let flow = result.column("flow2")?.f64()?;
    assert_eq!((flow.get(0), flow.get(1)), (Some(3.0), None));
    fwrite(result, &path)?;
    assert_eq!(fread(path)?.collect()?.width(), 3);
    Ok(())
}

#[test]
fn csv_options_control_missing_fields_without_changing_defaults() -> PolarsResult<()> {
    let dir = tempdir()?;
    let input = dir.path().join("input.txt");
    fs::write(&input, "site,x\nA,NA\nB,2\n")?;
    let options = CsvReadOptions::default()
        .map_parse_options(|p| p.with_null_values(Some(NullValues::AllColumns(vec!["NA".into()]))));
    let data = read_csv_with(input, options)?.collect()?;
    assert!(data.column("x")?.i64()?.iter().eq([None, Some(2)]));

    let path = dir.path().join("out.csv");
    write_csv_with(data.clone(), &path, "NA")?;
    assert_eq!(fs::read_to_string(&path)?, "site,x\nA,NA\nB,2\n");
    auto_write(data, &path)?;
    assert_eq!(fs::read_to_string(&path)?, "site,x\nA,\nB,2\n");
    Ok(())
}

#[test]
fn ipc_round_trip_preserves_schema_and_nulls() -> PolarsResult<()> {
    let dir = tempdir()?;
    let data = data_table!(flow = [Some(2_i32), None], site = ["北站", "A,1"])?;
    for ext in ["arrow", "FEATHER", "ipc"] {
        let path = dir.path().join(format!("flow.{ext}"));
        auto_write(data.clone(), &path)?;
        assert!(fs::read(&path)?.starts_with(b"ARROW1"));
        let out = auto_read(path)?.collect()?;
        let flow = out.column("flow")?.i32()?;
        assert_eq!((flow.get(0), flow.get(1)), (Some(2), None));
        assert_eq!(out.column("site")?.str()?.get(0), Some("北站"));
    }
    Ok(())
}

#[test]
fn unsupported_extensions_leave_files_untouched() -> PolarsResult<()> {
    let dir = tempdir()?;
    for name in ["data", "data.unknown"] {
        let path = dir.path().join(name);
        assert!(auto_write(data_table!(x = [1])?, &path).is_err());
        assert!(!path.exists());
        fs::write(&path, "x\n1\n")?;
        assert!(auto_read(&path).is_err());
        assert!(auto_write(data_table!(x = [2])?, &path).is_err());
        assert_eq!(fs::read_to_string(path)?, "x\n1\n");
    }
    Ok(())
}

#[test]
fn failed_query_does_not_truncate_output() -> PolarsResult<()> {
    let dir = tempdir()?;
    let path = dir.path().join("output.csv");
    assert!(fread(&path).is_err());
    fs::write(&path, "existing\n")?;
    let invalid = data_table!(x = [1])?.select(["missing"]);
    assert!(fwrite(invalid, &path).is_err());
    assert_eq!(fs::read_to_string(path)?, "existing\n");
    Ok(())
}
