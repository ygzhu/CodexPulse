use anyhow::Result;
use sha2::{Digest, Sha256};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};

const BOUNDARY_BYTES: usize = 512;

// Validate the append point without keeping a fragment of the conversation.
pub fn read_boundary(file: &mut File, offset: u64) -> Result<[u8; 32]> {
    let start = offset.saturating_sub(BOUNDARY_BYTES as u64);
    file.seek(SeekFrom::Start(start))?;
    let mut buffer = [0; BOUNDARY_BYTES];
    let tail = &mut buffer[..(offset - start) as usize];
    file.read_exact(tail)?;
    Ok(Sha256::digest(tail).into())
}
