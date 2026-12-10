use crate::{DataFrame, PolarsResult};
use polars_io::prelude::{IpcReader, IpcWriter, SerReader, SerWriter};
use std::io::Cursor;

/// 浅复制：新表共享原表的列缓冲区，不逐行复制数据。
pub fn copy(data: &DataFrame) -> DataFrame {
    data.clone()
}

/// 深复制：通过内存中的 Arrow IPC 重建列缓冲区，不读写磁盘。
pub fn deepcopy(data: &DataFrame) -> PolarsResult<DataFrame> {
    if data.width() == 0 {
        return Ok(copy(data));
    }
    let mut bytes = Vec::new();
    IpcWriter::new(&mut bytes).finish(&mut copy(data))?;
    IpcReader::new(Cursor::new(bytes)).finish()
}
