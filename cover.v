module main

import crypto.sha256
import encoding.base64
import os
import rand
import elliotchance.vsql.vsql

// cover_size is the most that the width and the height of a cover can be. The
// cover art of a file that is larger is made smaller to fit in it.
const cover_size = 256

// Cover is the cover art of one or more files.
struct Cover {
	// id is from the image, so the same cover art of several files is one
	// cover.
	id string
	// data is a JPEG.
	data []u8
}

// cover_content_type is what every cover is stored as, and cover_format is the
// name of that format.
const cover_content_type = 'image/jpeg'
const cover_format = 'jpeg'

// read_cover reads the cover art of an audio file with ffmpeg, which is none if
// the file doesn't have any (or it can't be read).
fn read_cover(path string) ?Cover {
	out := os.join_path(os.temp_dir(), 'turnip-cover-${rand.hex(16)}.jpg')
	defer {
		os.rm(out) or {}
	}

	// The cover art is a video stream of one frame. It's only made smaller,
	// never larger, and it keeps its shape.
	result := os.exec(['ffmpeg', '-v', 'error', '-y', '-i', path, '-an', '-map', '0:v:0', '-frames:v',
		'1', '-vf',
		"scale='min(${cover_size},iw)':'min(${cover_size},ih)':force_original_aspect_ratio=decrease",
		'-c:v', 'mjpeg', '-q:v', '3', '-f', 'image2', out])
	if result.exit_code != 0 {
		return none
	}
	data := os.read_bytes(out) or { return none }
	if data.len == 0 {
		return none
	}

	return Cover{
		id:   cover_id(data)
		data: data
	}
}

// cover_id is the ID of an image, which is the same for the same image.
fn cover_id(data []u8) string {
	return sha256.sum(data).hex()[..16]
}

// cover_ids returns the IDs of the covers that are in the database.
fn cover_ids(mut db vsql.Connection) !map[string]bool {
	mut ids := map[string]bool{}
	for row in db.query('SELECT id FROM covers')! {
		ids[row.get_string('ID')!] = true
	}

	return ids
}

// add_cover adds a cover if it's not in ids (see cover_ids) already.
fn add_cover(mut db vsql.Connection, mut ids map[string]bool, cover Cover) ! {
	if cover.id in ids {
		return
	}

	// A JPEG always says how large it is.
	width, height := jpeg_dimensions(cover.data) or { 0, 0 }
	mut insert := db.prepare('INSERT INTO covers (id, content_type, format, size, width, height, data) VALUES (?, ?, ?, ?, ?, ?, ?)')!
	insert.query({
		'?1': vsql.new_varchar_value(cover.id)
		'?2': vsql.new_varchar_value(cover_content_type)
		'?3': vsql.new_varchar_value(cover_format)
		'?4': vsql.new_integer_value(cover.data.len)
		'?5': vsql.new_integer_value(width)
		'?6': vsql.new_integer_value(height)
		'?7': vsql.new_varchar_value(base64.encode(cover.data))
	})!
	ids[cover.id] = true
}

// jpeg_dimensions is the width and the height of a JPEG, which are in the
// segment that starts its frame. It's none if the image isn't a JPEG that can
// be read.
fn jpeg_dimensions(data []u8) ?(int, int) {
	if data.len < 4 || data[0] != 0xff || data[1] != 0xd8 {
		return none
	}
	mut pos := 2
	for pos + 4 <= data.len {
		if data[pos] != 0xff {
			return none
		}
		marker := data[pos + 1]
		// A marker can have more 0xff before it, as padding.
		if marker == 0xff {
			pos++
			continue
		}
		// The markers that have nothing after them.
		if marker == 0x01 || (marker >= 0xd0 && marker <= 0xd8) {
			pos += 2
			continue
		}
		length := int(data[pos + 2]) << 8 | int(data[pos + 3])
		// A start of frame, which is every 0xc0 to 0xcf that is not a table.
		if marker >= 0xc0 && marker <= 0xcf && marker !in [u8(0xc4), 0xc8, 0xcc] {
			if pos + 9 > data.len {
				return none
			}
			height := int(data[pos + 5]) << 8 | int(data[pos + 6])
			width := int(data[pos + 7]) << 8 | int(data[pos + 8])

			return width, height
		}
		if length < 2 {
			return none
		}
		pos += 2 + length
	}

	return none
}

// is_cover_id is if s can be the ID of a cover.
fn is_cover_id(s string) bool {
	return s.len == 16 && s.bytes().all(it.is_hex_digit())
}

// find_cover returns the content type and the image of a cover.
fn find_cover(db_path string, id string) !(string, []u8) {
	if !is_cover_id(id) {
		return error('not a cover')
	}

	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	mut find := db.prepare('SELECT content_type, data FROM covers WHERE id = ?')!
	for row in find.query({
		'?1': vsql.new_varchar_value(id)
	})! {
		return row.get_string('CONTENT_TYPE')!, base64.decode(row.get_string('DATA')!)
	}

	return error('not a cover')
}
