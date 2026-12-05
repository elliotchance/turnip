module main

import crypto.sha256
import encoding.base64
import os
import time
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
	input := cover_input(path) or { return none }
	defer {
		os.rm(out) or {}
		if input != path {
			os.rm(input) or {}
		}
	}

	// The cover art is a video stream of one frame. It's only made smaller,
	// never larger, and it keeps its shape.
	result := os.exec(['ffmpeg', '-v', 'error', '-y', '-i', input, '-an', '-map', '0:v:0', '-frames:v',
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

// cover_input is what ffmpeg reads the cover art of an audio file from. That's
// the image of its tag (see tag_picture), in a temporary file that the
// caller removes, as ffmpeg reads the whole of an audio file to find it, which
// takes seconds for a long mix. Otherwise it's the audio file.
fn cover_input(audio string) !string {
	picture := tag_picture(audio) or { return audio }
	input := os.join_path(os.temp_dir(), 'turnip-picture-${rand.hex(16)}')
	os.write_file(input, picture.bytestr())!
	return input
}

// tag_picture is the cover art of the tag of an audio file, read by turnip
// itself: the first picture of an ID3v2 tag (MP3) or the cover of an MP4 file
// (M4A). It's none for a file without one, which ffmpeg then reads.
fn tag_picture(path string) ?[]u8 {
	if picture := id3_picture(path) {
		return picture
	}
	return mp4_picture(path)
}

// cover_art_size is the bytes of the cover art of an audio file as it is in the
// file, or 0 if it can't be read.
fn cover_art_size(path string) int {
	if picture := tag_picture(path) {
		return picture.len
	}
	out := os.join_path(os.temp_dir(), 'turnip-cover-${rand.hex(16)}.bin')
	defer {
		os.rm(out) or {}
	}

	// The image is copied out as it is.
	result := os.exec(['ffmpeg', '-v', 'error', '-y', '-i', path, '-an', '-map', '0:v:0', '-frames:v',
		'1', '-c:v', 'copy', '-f', 'image2', out])
	if result.exit_code != 0 {
		return 0
	}

	return int(os.file_size(out))
}

// cover_id is the ID of an image, which is the same for the same image.
fn cover_id(data []u8) string {
	return cover_id_prefix + sha256.sum(data).hex()[..15]
}

// cover_ids returns the IDs of the covers that are in the database.
fn cover_ids(mut db Db) !map[string]bool {
	mut ids := map[string]bool{}
	for row in db.query('SELECT id FROM covers')! {
		ids[row.get_string('ID')!] = true
	}

	return ids
}

// add_cover adds a cover if it's not in ids (see cover_ids) already.
fn add_cover(mut db Db, mut ids map[string]bool, cover Cover) ! {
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
	return s.len == 16 && s.starts_with(cover_id_prefix) && s.bytes().all(it.is_hex_digit())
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

// cover_file_setting is the setting of whether the folder of each mix has its
// cover art as cover_file_name (see write_cover_files), which is false by
// default.
const cover_file_setting = 'cover_file'
const cover_file_name = 'cover.jpg'

// write_cover_files writes the cover art of the mixes to cover_file_name in
// their folders, when cover_file_setting is true. It's of the first mix of the
// folder (in the order of their paths) that has cover art, as it is in the
// file when that's a JPEG. One that is there already is replaced when it's
// not that (such as one that was moved there with another mix), and is left
// as it is when it is, so that it's not written each time. One that can't be
// written is said, and the others are still written. paths are the mixes whose
// folders are written, none is every folder.
fn write_cover_files(mut db Db, paths ?[]string) ! {
	mut enabled := false
	for row in db.query("SELECT setting FROM settings WHERE name = '${cover_file_setting}'")! {
		enabled = row.get_string('SETTING')! == 'true'
	}
	if !enabled {
		return
	}
	// Only the folders of the mixes that were changed, if they are given.
	mut dirs := map[string]bool{}
	mut some := false
	if only := paths {
		some = true
		for path in only {
			dirs[os.dir(path)] = true
		}
	}
	mut done := map[string]bool{}
	for row in db.query("SELECT path, cover_format, cover_size FROM mixes_data WHERE cover_id <> '' ORDER BY path")! {
		path := row.get_string('PATH')!
		dir := os.dir(path)
		if done[dir] || (some && dir !in dirs) {
			continue
		}
		done[dir] = true
		dest := os.join_path(dir, cover_file_name)
		if !os.exists(path) {
			continue
		}
		format := row.get_string('COVER_FORMAT')!
		size := row.get('COVER_SIZE')!.int_value()
		write_cover_file_if_changed(path, format, size, dest) or {
			eprintln('failed ${dest}: ${err}')
		}
	}
}

// write_cover_file_if_changed writes the cover art of an audio file to dest
// (see write_cover_file) unless dest is that already. A JPEG is as it is in
// the file, so it's that if it's as large (size is the bytes of the cover art
// in the file). Anything else is made a JPEG, which is only known to be the
// same by making it.
fn write_cover_file_if_changed(audio string, format string, size i64, dest string) ! {
	sw := time.new_stopwatch()
	if !os.exists(dest) {
		write_cover_file(audio, format, dest)!
		log_file('cover', dest, sw.elapsed())
		return
	}
	if format == cover_format {
		if size > 0 && os.file_size(dest) == u64(size) {
			return
		}
		write_cover_file(audio, format, dest)!
		log_file('cover', dest, sw.elapsed())
		return
	}
	made := dest + '.turnip-${rand.hex(8)}.jpg'
	defer {
		os.rm(made) or {}
	}
	write_cover_file(audio, format, made)!
	if os.read_bytes(made)! != os.read_bytes(dest)! {
		os.mv(made, dest)!
		log_file('cover', dest, sw.elapsed())
	}
}

// write_cover_file writes the cover art of an audio file to a JPEG file, which
// is the image as it is in the audio file when it's a JPEG.
fn write_cover_file(audio string, format string, dest string) ! {
	out := dest + '.turnip-${rand.hex(8)}'
	input := cover_input(audio)!
	defer {
		os.rm(out) or {}
		if input != audio {
			os.rm(input) or {}
		}
	}
	codec := if format == cover_format { ['-c:v', 'copy'] } else { ['-c:v', 'mjpeg', '-q:v', '2'] }
	mut args := ['ffmpeg', '-v', 'error', '-y', '-i', input, '-an', '-map', '0:v:0', '-frames:v',
		'1']
	args << codec
	args << ['-f', 'image2', out]
	result := os.exec(args)
	if result.exit_code != 0 || !os.exists(out) || os.file_size(out) == 0 {
		return error(result.output.trim_space())
	}
	// It's only there when it's whole.
	os.mv(out, dest)!
}

// cover_image is the image that a cover is set to (see -set-cover): a file,
// which can start with ~ (the home directory), or an http or https address,
// which is downloaded. A JPEG or a PNG is as it is, and any other image (such
// as a WebP, an AVIF or a GIF) is made one (see convert_image), as they are
// what the tags of audio files can have. It's an error for what isn't an image.
fn cover_image(source string) ![]u8 {
	image := if source.starts_with('http://') || source.starts_with('https://') {
		download_image(source)!
	} else {
		path := if source == '~' || source.starts_with('~/') {
			os.home_dir() + source[1..]
		} else {
			source
		}
		os.read_bytes(path) or { return error('the cover ${source} can not be read: ${err}') }
	}
	if _ := image_mime_type(image) {
		return image
	}

	return convert_image(image) or {
		return error('the cover ${source} is not an image that can be read: ${err.msg()}')
	}
}

// convert_image is an image of another type (such as a WebP) as a JPEG, or as
// a PNG when it can be see-through (so that isn't lost), with FFmpeg. An image
// that moves (such as a GIF) is its first frame.
fn convert_image(image []u8) ![]u8 {
	input := os.join_path(os.temp_dir(), 'turnip-image-${rand.hex(16)}')
	output := input + '-out'
	defer {
		os.rm(input) or {}
		os.rm(output) or {}
	}
	os.write_file(input, image.bytestr())!
	probed := os.exec(['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries',
		'stream=pix_fmt', '-of', 'csv=p=0', input])
	if probed.exit_code != 0 || probed.output.trim_space() == '' {
		return error(if probed.output.trim_space() == '' {
			'it has no image'
		} else {
			probed.output.trim_space()
		})
	}
	codec := if has_alpha(probed.output.trim_space()) {
		['-c:v', 'png', '-f', 'image2', '-update', '1']
	} else {
		['-c:v', 'mjpeg', '-q:v', '2', '-f', 'image2', '-update', '1']
	}
	mut args := ['ffmpeg', '-v', 'error', '-y', '-i', input, '-an', '-map', '0:v:0', '-frames:v',
		'1']
	args << codec
	args << output
	result := os.exec(args)
	if result.exit_code != 0 || !os.exists(output) || os.file_size(output) == 0 {
		return error(result.output.trim_space())
	}
	converted := os.read_bytes(output)!
	image_mime_type(converted)!

	return converted
}

// has_alpha is if a pixel format of FFmpeg (such as "rgba" or "yuva420p") can
// be see-through. A palette can be too.
fn has_alpha(pix_fmt string) bool {
	return pix_fmt.starts_with('yuva') || pix_fmt.starts_with('ya') || pix_fmt == 'pal8'
		|| pix_fmt.contains('rgba') || pix_fmt.contains('argb') || pix_fmt.contains('bgra')
		|| pix_fmt.contains('abgr')
}

// download_image downloads an image with curl, as a browser would (some sites
// don't answer anything else).
fn download_image(url string) ![]u8 {
	out := os.join_path(os.temp_dir(), 'turnip-download-${rand.hex(16)}')
	defer {
		os.rm(out) or {}
	}
	result := os.exec(['curl', '--fail', '--silent', '--show-error', '--location', '--max-time',
		'60', '--max-filesize', '50000000', '--user-agent',
		'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15',
		'--output', out, '--', url])
	if result.exit_code != 0 {
		return error('the cover ${url} can not be downloaded: ${result.output.trim_space()}')
	}

	return os.read_bytes(out)!
}

// image_mime_type is the type of an image from its first bytes, which is an
// error for what isn't a JPEG or a PNG.
// image_dimensions is the width and height of a JPEG (see jpeg_dimensions) or
// a PNG, which are 0 if they can't be read.
fn image_dimensions(image []u8) (int, int) {
	if image.len > 24 && image[..8] == [u8(0x89), `P`, `N`, `G`, `\r`, `\n`, 0x1a, `\n`] {
		return id3_be(image[16..20]), id3_be(image[20..24])
	}
	return jpeg_dimensions(image) or { 0, 0 }
}

fn image_mime_type(image []u8) !string {
	if image.len > 3 && image[0] == 0xff && image[1] == 0xd8 && image[2] == 0xff {
		return 'image/jpeg'
	}
	if image.len > 8 && image[..8] == [u8(0x89), `P`, `N`, `G`, `\r`, `\n`, 0x1a, `\n`] {
		return 'image/png'
	}

	return error('not a JPEG or a PNG')
}
