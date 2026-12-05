module main

import os

// ffprobe only reports the ID3 frames that FFmpeg knows, which doesn't include
// GRP1 (where iTunes and Apple Music put the grouping). So the frames it leaves
// out are read from the ID3v2 tag here.

// id3_text_frames returns the text frames (by frame ID, such as "TIT2" or
// "GRP1") of the ID3v2 tag at the start of a file. It's empty if the file
// doesn't start with a tag that can be read.
fn id3_text_frames(path string) map[string]string {
	mut frames := map[string]string{}
	mut f := os.open(path) or { return frames }
	defer {
		f.close()
	}

	header := f.read_bytes_at(10, 0)
	if header.len < 10 || header[..3].bytestr() != 'ID3' {
		return frames
	}
	version := header[3]
	flags := header[5]

	// Unsynchronisation (0x80) changes the bytes of the whole tag. It's rare, so
	// it's not supported.
	if version < 2 || version > 4 || flags & 0x80 != 0 {
		return frames
	}

	tag := f.read_bytes_at(id3_syncsafe(header[6..10]), 10)
	mut pos := 0
	if flags & 0x40 != 0 && version > 2 && tag.len >= 4 {
		// Skip the extended header. The size doesn't include itself in 2.3.
		pos = if version == 4 { id3_syncsafe(tag[..4]) } else { id3_be(tag[..4]) + 4 }
	}

	// ID3v2.2 has frame IDs and sizes of 3 bytes and no flags.
	id_len := if version == 2 { 3 } else { 4 }
	header_len := if version == 2 { 6 } else { 10 }
	for pos + header_len <= tag.len && tag[pos] != 0 {
		id := tag[pos..pos + id_len].bytestr()
		raw_size := tag[pos + id_len..pos + id_len * 2]
		size := if version == 4 { id3_syncsafe(raw_size) } else { id3_be(raw_size) }
		pos += header_len
		if size <= 0 || pos + size > tag.len {
			break
		}

		if (id[0] == `T` && !id.starts_with('TXX')) || id in ['GRP1', 'GP1'] {
			frames[id] = id3_decode_text(tag[pos..pos + size])
		}
		pos += size
	}

	return frames
}

fn id3_syncsafe(b []u8) int {
	mut n := u32(0)
	for c in b {
		n = n << 7 | u32(c & 0x7f)
	}
	return int(n)
}

fn id3_be(b []u8) int {
	mut n := u32(0)
	for c in b {
		n = n << 8 | u32(c)
	}
	return int(n)
}

// id3_decode_text decodes the body of a text frame, which is the encoding
// followed by the text. Only the first value is returned if there are several.
fn id3_decode_text(body []u8) string {
	if body.len < 2 {
		return ''
	}

	data := body[1..]
	mut runes := []rune{}
	match body[0] {
		0 {
			// ISO-8859-1
			for c in data {
				if c == 0 {
					break
				}
				runes << rune(c)
			}
		}
		1, 2 {
			// UTF-16 with a BOM, or UTF-16BE without one.
			mut big_endian := body[0] == 2
			mut i := 0
			if data.len >= 2 && data[0] == 0xff && data[1] == 0xfe {
				big_endian = false
				i = 2
			} else if data.len >= 2 && data[0] == 0xfe && data[1] == 0xff {
				big_endian = true
				i = 2
			}
			for i + 1 < data.len {
				mut unit := id3_utf16_unit(data, i, big_endian)
				i += 2
				if unit == 0 {
					break
				}
				if unit >= 0xd800 && unit < 0xdc00 && i + 1 < data.len {
					low := id3_utf16_unit(data, i, big_endian)
					if low >= 0xdc00 && low < 0xe000 {
						unit = 0x10000 + ((unit - 0xd800) << 10) + (low - 0xdc00)
						i += 2
					}
				}
				runes << rune(unit)
			}
		}
		else {
			// UTF-8
			return data.bytestr().all_before('\0').trim_space()
		}
	}

	return runes.string().trim_space()
}

fn id3_utf16_unit(data []u8, i int, big_endian bool) u32 {
	if big_endian {
		return u32(data[i]) << 8 | u32(data[i + 1])
	}
	return u32(data[i + 1]) << 8 | u32(data[i])
}
