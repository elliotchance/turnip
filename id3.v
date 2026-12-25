module main

import os

// ffprobe only reports the ID3 frames that FFmpeg knows, which doesn't include
// GRP1 (where iTunes and Apple Music put the grouping). So the frames it leaves
// out are read from the ID3v2 tag here.

// Id3ReadFrame is a frame of an ID3v2 tag as it is read (Id3Frame is one to
// write): its ID (such as "TIT2"), its flags (always 0 in ID3v2.2) and its
// body.
struct Id3ReadFrame {
	id    string
	flags int
	body  []u8
}

// id3_frames returns the frames of the ID3v2 tag at the start of a file, in
// order, and its version (2, 3 or 4). Only the tag is read, not the audio. It's
// none if the file doesn't start with a tag that can be read.
fn id3_frames(path string) ?([]Id3ReadFrame, int) {
	mut f := os.open(path) or { return none }
	defer {
		f.close()
	}

	header := f.read_bytes_at(10, 0)
	if header.len < 10 || header[..3].bytestr() != 'ID3' {
		return none
	}
	version := int(header[3])
	flags := header[5]

	// Unsynchronisation (0x80) changes the bytes of the whole tag. It's rare, so
	// it's not supported.
	if version < 2 || version > 4 || flags & 0x80 != 0 {
		return none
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
	mut frames := []Id3ReadFrame{}
	for pos + header_len <= tag.len && tag[pos] != 0 {
		id := tag[pos..pos + id_len].bytestr()
		raw_size := tag[pos + id_len..pos + id_len * 2]
		size := if version == 4 { id3_syncsafe(raw_size) } else { id3_be(raw_size) }
		frame_flags := if version == 2 { 0 } else { id3_be(tag[pos + 8..pos + 10]) }
		pos += header_len
		if size <= 0 || pos + size > tag.len {
			break
		}
		frames << Id3ReadFrame{
			id:    id
			flags: frame_flags
			body:  tag[pos..pos + size]
		}
		pos += size
	}

	return frames, version
}

// id3_text_frames returns the text frames (by frame ID, such as "TIT2" or
// "GRP1") of the ID3v2 tag at the start of a file. It's empty if the file
// doesn't start with a tag that can be read.
fn id3_text_frames(path string) map[string]string {
	mut texts := map[string]string{}
	frames, _ := id3_frames(path) or { return texts }
	for frame in frames {
		id := frame.id
		if (id[0] == `T` && !id.starts_with('TXX')) || id in ['GRP1', 'GP1'] {
			texts[id] = id3_decode_text(frame.body)
		}
	}

	return texts
}

// id3_text_values are the values of the first text frame of the ID3v2 tag at
// the start of a file that has one of the IDs (such as TCON, or TCO in
// ID3v2.2). A frame can have several values, which ID3v2.4 has between NULs
// (see id3_decode_values), and ffprobe only reports the first. It's empty if
// the file doesn't have the frame.
fn id3_text_values(path string, ids []string) []string {
	frames, _ := id3_frames(path) or { return [] }
	for frame in frames {
		if frame.id in ids {
			return id3_decode_values(frame.body)
		}
	}

	return []
}

// id3_decode_values decodes the body of a text frame, which is the encoding
// followed by the text, into each of its values: the ones that are between
// NULs. In UTF-16 each value can start with its own byte order mark. The empty
// values are left out.
fn id3_decode_values(body []u8) []string {
	if body.len < 2 {
		return []
	}

	data := body[1..]
	mut values := []string{}
	match body[0] {
		0 {
			// ISO-8859-1
			mut runes := []rune{}
			for c in data {
				if c == 0 {
					values << runes.string()
					runes = []rune{}
				} else {
					runes << rune(c)
				}
			}
			values << runes.string()
		}
		1, 2 {
			// UTF-16 with a BOM, or UTF-16BE without one.
			default_big := body[0] == 2
			mut big_endian := default_big
			mut runes := []rune{}
			mut i := 0
			mut at_start := true
			for i + 1 < data.len {
				if at_start {
					at_start = false
					if data[i] == 0xff && data[i + 1] == 0xfe {
						big_endian = false
						i += 2
						continue
					} else if data[i] == 0xfe && data[i + 1] == 0xff {
						big_endian = true
						i += 2
						continue
					}
				}
				mut unit := id3_utf16_unit(data, i, big_endian)
				i += 2
				if unit == 0 {
					values << runes.string()
					runes = []rune{}
					big_endian = default_big
					at_start = true
					continue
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
			values << runes.string()
		}
		else {
			// UTF-8
			values = data.bytestr().split('\0')
		}
	}

	return values.map(it.trim_space()).filter(it != '')
}

// id3_picture returns the image of the first picture (APIC, or PIC in
// ID3v2.2) of the ID3v2 tag at the start of a file, which is the cover art that
// ffmpeg would find first. Reading it from the tag is much faster than ffmpeg,
// which reads the whole file. It's none for a file without one, or with one
// that is compressed, encrypted or unsynchronised (which ffmpeg can read).
fn id3_picture(path string) ?[]u8 {
	frames, version := id3_frames(path)?
	for frame in frames {
		if frame.id !in ['APIC', 'PIC'] {
			continue
		}
		mut body := frame.body.clone()
		if version == 4 {
			// Unsynchronised, encrypted or compressed.
			if frame.flags & 0x000e != 0 {
				return none
			}
			// The group of the frame, then the length of the data.
			if frame.flags & 0x0040 != 0 && body.len > 0 {
				body = body[1..].clone()
			}
			if frame.flags & 0x0001 != 0 && body.len >= 4 {
				body = body[4..].clone()
			}
		} else if version == 3 {
			// Compressed or encrypted.
			if frame.flags & 0x00c0 != 0 {
				return none
			}
			if frame.flags & 0x0020 != 0 && body.len > 0 {
				body = body[1..].clone()
			}
		}
		return id3_picture_data(body, version)
	}

	return none
}

// id3_picture_data is the image of the body of a picture frame: the encoding
// of the description, the MIME type (ended by a 0, or 3 letters in ID3v2.2),
// the picture type and the description (ended by a 0, or two in UTF-16), then
// the image.
fn id3_picture_data(body []u8, version int) ?[]u8 {
	if body.len < 2 {
		return none
	}
	encoding := body[0]
	mut pos := 1
	if version == 2 {
		pos += 3
	} else {
		for pos < body.len && body[pos] != 0 {
			pos++
		}
		pos++
	}
	// The picture type.
	pos++
	if encoding == 1 || encoding == 2 {
		for pos + 1 < body.len && !(body[pos] == 0 && body[pos + 1] == 0) {
			pos += 2
		}
		pos += 2
	} else {
		for pos < body.len && body[pos] != 0 {
			pos++
		}
		pos++
	}
	if pos >= body.len {
		return none
	}

	return body[pos..].clone()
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
