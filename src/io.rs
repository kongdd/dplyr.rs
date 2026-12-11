use crate::{DataFrame, Frame, PolarsError, PolarsResult};
pub use polars_io::prelude::{CsvReadOptions, NullValues};
use polars_io::prelude::{CsvWriter, IpcReader, IpcWriter, SerReader, SerWriter};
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
    match Format::from_path(path)? {
        Format::Csv => read_csv_with(path, CsvReadOptions::default()),
        Format::Ipc => IpcReader::new(File::open(path)?).finish().map(Frame::new),
    }
}

/// 按指定选项读取 CSV，不根据文件后缀判断格式。
pub fn read_csv_with(path: impl AsRef<Path>, options: CsvReadOptions) -> PolarsResult<Frame> {
    let file = File::open(path)?;
    options.into_reader_with_file_handle(file).finish().map(Frame::new)
}

/// 根据文件后缀覆盖写入 Frame 或 DataFrame；不支持的后缀不会创建或截断文件。
pub fn auto_write<T>(data: T, path: impl AsRef<Path>) -> PolarsResult<()>
where
    T: TryInto<DataFrame>,
    PolarsError: From<T::Error>,
{
    let path = path.as_ref();
    match Format::from_path(path)? {
        Format::Csv => write_csv_with(data, path, ""),
        Format::Ipc => {
            let mut data = data.try_into()?;
            IpcWriter::new(File::create(path)?).finish(&mut data)
        }
    }
}

/// 写入 CSV，以 `null` 表示缺测；查询失败时不会截断目标文件。
pub fn write_csv_with<T>(data: T, path: impl AsRef<Path>, null: &str) -> PolarsResult<()>
where
    T: TryInto<DataFrame>,
    PolarsError: From<T::Error>,
{
    let mut data = data.try_into()?;
    CsvWriter::new(File::create(path)?).with_null_value(null.into()).finish(&mut data)
}
