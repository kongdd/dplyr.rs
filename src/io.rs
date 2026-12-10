use crate::{DataFrame, Frame, PolarsError, PolarsResult};
use polars_io::prelude::{CsvReadOptions, CsvWriter, IpcReader, IpcWriter, SerReader, SerWriter};
use std::{fs::File, path::Path};

enum Format {
    Csv,
    Ipc,
}

impl Format {
    fn from_path(path: &Path) -> PolarsResult<Self> {
        let ext = path.extension().and_then(|s| s.to_str()).unwrap_or("");
        match ext.to_ascii_lowercase().as_str() {
            "csv" => Ok(Self::Csv),
            "arrow" | "feather" | "ipc" => Ok(Self::Ipc),
            _ => Err(PolarsError::InvalidOperation(
                format!("unsupported file extension: {}", path.display()).into(),
            )),
        }
    }
}

/// 根据本地文件后缀读取 CSV 或 Arrow IPC（含 Feather V2）。
pub fn auto_read(path: impl AsRef<Path>) -> PolarsResult<Frame> {
    let path = path.as_ref();
    let format = Format::from_path(path)?;
    let file = File::open(path)?;
    match format {
        Format::Csv => CsvReadOptions::default().into_reader_with_file_handle(file).finish(),
        Format::Ipc => IpcReader::new(file).finish(),
    }
    .map(Frame::new)
}

/// 根据文件后缀覆盖写入 Frame 或 DataFrame；不支持的后缀不会创建或截断文件。
pub fn auto_write<T>(data: T, path: impl AsRef<Path>) -> PolarsResult<()>
where
    T: TryInto<DataFrame>,
    PolarsError: From<T::Error>,
{
    let path = path.as_ref();
    let format = Format::from_path(path)?;
    let mut data = data.try_into()?;
    let file = File::create(path)?;
    match format {
        Format::Csv => CsvWriter::new(file).finish(&mut data),
        Format::Ipc => IpcWriter::new(file).finish(&mut data),
    }
}
