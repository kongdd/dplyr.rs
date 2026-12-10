use dplyr::{copy, data_table, deepcopy, PolarsResult};

#[test]
fn shallow_copy_shares_values_but_deepcopy_detaches_them() -> PolarsResult<()> {
    let data =
        data_table!(x = [1_i64, 2], site = [Some("a long station name"), None])?.collect()?;
    let shallow = copy(&data);
    let deep = deepcopy(&data)?;
    assert_eq!(data.schema(), deep.schema());
    assert!(data.equals_missing(&deep));
    let values = |d: &dplyr::DataFrame| {
        Ok::<_, dplyr::PolarsError>(d.column("x")?.i64()?.cont_slice()?.as_ptr())
    };
    assert_eq!(values(&data)?, values(&shallow)?);
    assert_ne!(values(&data)?, values(&deep)?);
    Ok(())
}
