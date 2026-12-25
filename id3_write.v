module main

import os

// id3_padding is the space that is left after the frames when a tag has to be
// made larger, so that the next change to it doesn't have to write the whole
// file again.
const id3_padding = 4096

// id3_text_fields are the fields of an audio file that are a text frame of its
// own, with the ID of the frame.
const id3_text_fields = {
	'title':        'TIT2'
	'artist':       'TPE1'
	'album_artist': 'TPE2'
	'album':        'TALB'
	'genre':        'TCON'
	'composer':     'TCOM'
}

// id3_fields are the fields of an audio file that can be written to its tag, in
// the order that a mix has them.
const id3_fields = ['grouping', 'track_number', 'track_total', 'disc_number', 'disc_total', 'artist',
	'album_artist', 'title', 'album', 'date', 'genre', 'comment', 'composer', 'cover']

// Id3Frame is a frame of a tag as it is in the file, with its header.
struct Id3Frame {
	id  string
	raw []u8
}

// Id3Tag is the ID3v2 tag at the start of a file.
struct Id3Tag {
	// header is the 10 bytes before the frames.
	header  []u8
	version int
	// size is how long the tag is after the header, with its padding.
	size   int
	frames []Id3Frame
}

// id3_read_tag reads the ID3v2 tag at the start of a file, to change it.
fn id3_read_tag(path string) !Id3Tag {
	mut f := os.open(path)!
	defer {
		f.close()
	}
	header := f.read_bytes_at(10, 0)
	if header.len < 10 || header[..3].bytestr() != 'ID3' {
		return error('${path} has no ID3v2 tag, which is the only kind of tag that can be written')
	}
	version := int(header[3])
	flags := header[5]
	// What is rare isn't supported, rather than risking the tag: ID3v2.2,
	// unsynchronisation, an extended header (it can have a checksum of the
	// frames) and a footer (a copy of the header after the tag).
	if version < 3 || version > 4 || flags & 0xf0 != 0 {
		return error('${path} has an ID3v2.${version} tag with flags ${flags:02x}, which can not be written')
	}
	size := id3_syncsafe(header[6..10])
	tag := f.read_bytes_at(size, 10)
	if tag.len != size {
		return error('${path} is shorter than its ID3v2 tag')
	}

	return Id3Tag{
		header:  header
		version: version
		size:    size
		frames:  id3_parse_frames(tag, version) or { return error('${path}: ${err.msg()}') }
	}
}

// id3_write_frames writes the frames of the tag of a file, in place of the ones
// that tag has (which is the tag as it was read from the file).
//
// When the tag has the room (it usually has padding) only the tag is written.
// Otherwise the whole file is written again with a larger tag, to a file beside
// it that then replaces it.
fn id3_write_frames(path string, tag Id3Tag, new_frames []Id3Frame) ! {
	frames := id3_join(new_frames)
	if frames.len <= tag.size {
		// It fits: the rest of the tag is padding.
		mut content := frames.clone()
		content << []u8{len: tag.size - frames.len}
		mut out := os.open_file(path, 'r+')!
		defer {
			out.close()
		}
		out.write_to(10, content)!

		return
	}

	// The tag has to be larger, so the audio after it moves.
	new_len := frames.len + id3_padding
	mut new_header := tag.header.clone()
	for i in 0 .. 4 {
		new_header[6 + i] = u8((new_len >> (7 * (3 - i))) & 0x7f)
	}
	// It has all of the audio after the old tag.
	size := u64(10 + new_len) + os.file_size(path) - u64(10 + tag.size)
	temp := '${path}.turnip-${os.getpid()}'
	mut out := os.create(temp)!
	id3_copy_with_tag(mut out, path, new_header, frames, new_len, tag.size) or {
		out.close()
		os.rm(temp) or {}
		return err
	}
	replace_with_written(mut out, temp, path, size)!
}

fn C.fsync(fd i32) i32

// replace_with_written replaces a file with the one that was written beside it
// (temp, which is still open as out), but only when all of it is on the disk
// and it's as large as it should be (size). Otherwise the file is left as it
// was: a read of the file that failed part of the way, or a disk that is full,
// would otherwise replace a mix with a shorter one, which loses its audio.
fn replace_with_written(mut out os.File, temp string, path string, size u64) ! {
	// A buffer that can't be written makes the copy shorter, which is found
	// by its size.
	out.flush()
	flushed := C.fsync(out.fd) == 0
	out.close()
	if !flushed {
		os.rm(temp) or {}
		return error('${path} was not changed, as the copy of it could not be written to the disk')
	}
	written := os.file_size(temp)
	if written != size {
		os.rm(temp) or {}
		return error('${path} was not changed, as the copy of it has ${written} bytes rather than ${size}')
	}
	// It keeps the permissions of the file it replaces.
	if st := os.stat(path) {
		os.chmod(temp, int(st.mode & 0o7777)) or {}
	}
	// A rename, which replaces the file at once (they're in the same
	// directory), rather than os.mv, which would copy it if it couldn't.
	os.rename(temp, path) or {
		os.rm(temp) or {}
		return err
	}
}

// id3_write_fields sets fields (of id3_fields) of the audio file in its ID3v2
// tag, in one write of the tag. Only the frames of those fields are changed, so
// the frames that other programs don't know (such as GRP1) are kept. A field with an empty value is removed from the
// tag. Nothing else in the tag is changed, and the file is not changed at all
// if any of the fields can't be written.
fn id3_write_fields(path string, sets []SetArg) ! {
	tag := id3_read_tag(path)!
	mut frames := tag.frames.clone()
	for set in sets {
		frames = id3_set_field(frames, tag.version, set.field, set.value)!
	}
	// After all of them, so that a number and its total can be set or removed
	// together.
	for id, name in id3_number_frames {
		if id3_frame_text(frames, id).starts_with('/') {
			return error('a ${name} total needs a ${name} number')
		}
	}
	id3_write_frames(path, tag, frames)!
}

// id3_number_frames are the frames that are a number and how many there are,
// such as "5/12", with what they count.
const id3_number_frames = {
	'TRCK': 'track'
	'TPOS': 'disc'
}

// id3_frame_text is the text of the first frame that has an ID, or empty if
// there is none.
fn id3_frame_text(frames []Id3Frame, id string) string {
	for frame in frames {
		if frame.id == id && frame.raw.len > 10 {
			return id3_decode_text(frame.raw[10..])
		}
	}

	return ''
}

// id3_set_field is the frames with a field set to a value, or without the
// field if the value is empty.
fn id3_set_field(frames []Id3Frame, version int, field string, value string) ![]Id3Frame {
	if field == 'genre' {
		return id3_put_text(frames, version, 'TCON', id3_genre_text(version, value))
	}
	// The genres as one value, as it is (see genre_file_value).
	if field == 'genre_text' {
		return id3_put_text(frames, version, 'TCON', value.trim_space())
	}
	if field in id3_text_fields {
		return id3_put_text(frames, version, id3_text_fields[field], value)
	}
	match field {
		'track_number', 'track_total', 'disc_number', 'disc_total' {
			// The number and the total are one frame ("5/12"), so the other
			// one is kept as the file has it. A number can be set with its
			// total, as it's written in the frame.
			id := if field.starts_with('track') { 'TRCK' } else { 'TPOS' }
			mut number, mut total := split_number_total(id3_frame_text(frames, id))
			if field.ends_with('_total') {
				if value.contains('/') {
					return error('"${value}" is not a value for ${field}')
				}
				total = value.trim_space()
			} else if value.contains('/') {
				number, total = split_number_total(value)
			} else {
				number = value.trim_space()
			}

			return id3_put_text(frames, version, id, if total == '' {
				number
			} else {
				'${number}/${total}'
			})
		}
		'grouping' {
			// The grouping is GRP1 for iTunes and Apple Music, and TIT1 for
			// most others (see probe). It's set where the file has it, and in
			// GRP1 if it has neither or both, which is the one that is read
			// first.
			if value == '' {
				return id3_put_text(id3_put_text(frames, version, 'GRP1', ''), version,
					'TIT1', '')
			}
			only_tit1 := frames.any(it.id == 'TIT1') && !frames.any(it.id == 'GRP1')

			return id3_put_text(frames, version, if only_tit1 { 'TIT1' } else { 'GRP1' },
				value)
		}
		'date' {
			if value != '' {
				check_date(value)!
			}
			// A date is no more than a day, so a time of day (TIME in ID3v2.3,
			// which is read as part of the date) goes.
			without_time := id3_put_text(frames, version, 'TIME', '')
			// ID3v2.4 has the date in one frame.
			if version == 4 {
				with := id3_put_text(without_time, version, 'TDRC', value)

				return id3_put_text(id3_put_text(with, version, 'TYER', ''), version,
					'TDAT', '')
			}
			// ID3v2.3 has the year in one frame and the day and month (DDMM)
			// in another, so there is no month without a day.
			parts := value.split('-')
			if parts.len == 2 {
				return error('the date of an ID3v2.3 tag is YYYY or YYYY-MM-DD, not "${value}"')
			}
			day := if parts.len == 3 { parts[2] + parts[1] } else { '' }
			with := id3_put_text(id3_put_text(without_time, version, 'TYER', parts[0]), version,
				'TDAT', day)

			return id3_put_text(with, version, 'TDRC', '')
		}
		'cover' {
			// The value is the file of the image (see cover_image), which is
			// the only picture of the file, as its front cover. Empty removes
			// them all.
			frame := if value == '' {
				[]u8{}
			} else {
				id3_picture_frame(version, os.read_bytes(value)!)!
			}

			return id3_put(frames, 'APIC', frame, fn (f Id3Frame) bool {
				return f.id == 'APIC'
			})
		}
		'comment' {
			// A file can have other comments that have a description, which
			// are for the programs that wrote them.
			frame := if value == '' { []u8{} } else { id3_comment_frame(version, value) }

			return id3_put(frames, 'COMM', frame, id3_is_plain_comment)
		}
		else {
			return error('${field} can not be written to an ID3v2 tag')
		}
	}
}

// id3_genre_text is the text of the genre frame (TCON) for genres (see
// split_genres). ID3v2.4 has each genre as a value of its own, between NULs.
// ID3v2.3 has no way to have several values, so they are written together
// (see join_genres), which is how they are read again.
fn id3_genre_text(version int, value string) string {
	genres := split_genres(value)
	if version == 4 {
		return genres.join('\0')
	}

	return join_genres(genres)
}

// id3_put_text is the frames with a text frame set, or without it if the value
// is empty.
fn id3_put_text(frames []Id3Frame, version int, id string, value string) []Id3Frame {
	frame := if value == '' { []u8{} } else { id3_text_frame(version, id, value) }

	return id3_put(frames, id, frame, fn [id] (f Id3Frame) bool {
		return f.id == id
	})
}

// id3_put is the frames with a frame in place of the first one that matches, or
// after the other frames if none does. Any more that match are left out, and
// all of them are if the frame is empty.
fn id3_put(frames []Id3Frame, id string, raw []u8, matches fn (Id3Frame) bool) []Id3Frame {
	mut result := []Id3Frame{}
	mut put := raw.len == 0
	for frame in frames {
		if !matches(frame) {
			result << frame
		} else if !put {
			result << Id3Frame{id, raw}
			put = true
		}
	}
	if !put {
		result << Id3Frame{id, raw}
	}

	return result
}

// id3_join is the frames as they are in a tag.
fn id3_join(frames []Id3Frame) []u8 {
	mut bytes := []u8{}
	for frame in frames {
		bytes << frame.raw
	}

	return bytes
}

// id3_copy_with_tag writes a tag and then what is after the tag of a file.
fn id3_copy_with_tag(mut out os.File, path string, header []u8, frames []u8, tag_len int, old_tag_len int) ! {
	write_all(mut out, header)!
	write_all(mut out, frames)!
	write_all(mut out, []u8{len: tag_len - frames.len})!

	mut f := os.open(path)!
	defer {
		f.close()
	}
	mut pos := u64(10 + old_tag_len)
	for {
		chunk := f.read_bytes_at(1024 * 1024, pos)
		if chunk.len == 0 {
			// The end of the file, or a read that failed (which is found
			// by the size, see replace_with_written).
			break
		}
		write_all(mut out, chunk)!
		pos += u64(chunk.len)
	}
}

// write_all writes all of some bytes to a file, which is an error if any of
// them aren't (such as when the disk is full).
fn write_all(mut out os.File, bytes []u8) ! {
	n := out.write(bytes)!
	if n != bytes.len {
		return error('only ${n} of ${bytes.len} bytes could be written')
	}
}

// id3_parse_frames is the frames of a tag (of ID3v2.3 or ID3v2.4, without its
// header). It's an error if there is anything in the tag that isn't a frame or
// padding, so that a tag that can't be read is not written.
fn id3_parse_frames(tag []u8, version int) ![]Id3Frame {
	mut frames := []Id3Frame{}
	mut pos := 0
	// The frames end at the padding, which is zeros.
	for pos + 10 <= tag.len && tag[pos] != 0 {
		id := tag[pos..pos + 4].bytestr()
		size := if version == 4 {
			id3_syncsafe(tag[pos + 4..pos + 8])
		} else {
			id3_be(tag[pos + 4..pos + 8])
		}
		end := pos + 10 + size
		if size <= 0 || end > tag.len || !id.bytes().all(it.is_capital() || it.is_digit()) {
			return error('the ID3v2 tag has a frame that can not be read, so it is not changed')
		}
		frames << Id3Frame{id, tag[pos..end].clone()}
		pos = end
	}
	if tag[pos..].any(it != 0) {
		return error('the ID3v2 tag has something after its frames that can not be read, so it is not changed')
	}

	return frames
}

// id3_is_plain_comment is if a frame is the comment of the file: a COMM frame
// that has no description.
fn id3_is_plain_comment(frame Id3Frame) bool {
	// The flags of the format (such as compression) change the body.
	if frame.id != 'COMM' || frame.raw.len < 15 || frame.raw[9] != 0 {
		return false
	}
	// The body is the encoding, a language of 3 letters, the description up to
	// a zero, and then the comment.
	encoding := frame.raw[10]
	mut rest := frame.raw[14..].clone()
	if encoding == 0 || encoding == 3 {
		return rest[0] == 0
	}
	// UTF-16, which can have a byte order mark.
	if rest.len >= 2 && ((rest[0] == 0xff && rest[1] == 0xfe) || (rest[0] == 0xfe && rest[1] == 0xff)) {
		rest = rest[2..]
	}

	return rest.len >= 2 && rest[0] == 0 && rest[1] == 0
}

// id3_comment_frame is a comment without a description. Its language is
// English, which is what most programs write and look for.
fn id3_comment_frame(version int, value string) []u8 {
	encoding, text := id3_encode(version, value)
	mut body := [encoding]
	body << 'eng'.bytes()
	// The description is empty, so it's only its end.
	if encoding == 1 {
		body << [u8(0xff), 0xfe, 0, 0]
	} else {
		body << u8(0)
	}
	body << text

	return id3_frame(version, 'COMM', body)
}

// id3_picture_frame is an APIC frame of an image (a JPEG or a PNG), as the
// front cover, without a description.
fn id3_picture_frame(version int, image []u8) ![]u8 {
	mut body := [u8(0)]
	body << image_mime_type(image)!.bytes()
	body << u8(0)
	// The front cover, and the end of the description, which is empty.
	body << [u8(3), 0]
	body << image

	return id3_frame(version, 'APIC', body)
}

// id3_text_frame is a text frame with a value.
fn id3_text_frame(version int, id string, value string) []u8 {
	encoding, text := id3_encode(version, value)
	mut body := [encoding]
	body << text

	return id3_frame(version, id, body)
}

// id3_encode is the encoding of text and the text in it. ID3v2.4 has it in
// UTF-8. That isn't in ID3v2.3, where it's in ISO-8859-1 if every character is,
// and otherwise in UTF-16 with a byte order mark.
fn id3_encode(version int, value string) (u8, []u8) {
	runes := value.runes()
	if version == 4 {
		return u8(3), value.bytes()
	}
	if runes.all(it < 256) {
		return u8(0), runes.map(u8(it))
	}

	mut text := [u8(0xff), 0xfe]
	for r in runes {
		mut units := [u32(r)]
		if r >= 0x10000 {
			c := u32(r) - 0x10000
			units = [0xd800 + (c >> 10), 0xdc00 + (c & 0x3ff)]
		}
		for unit in units {
			text << [u8(unit & 0xff), u8(unit >> 8)]
		}
	}

	return u8(1), text
}

// id3_frame is a frame with a body, and no flags.
fn id3_frame(version int, id string, body []u8) []u8 {
	mut frame := id.bytes()
	for i in 0 .. 4 {
		frame << if version == 4 {
			u8((body.len >> (7 * (3 - i))) & 0x7f)
		} else {
			u8((body.len >> (8 * (3 - i))) & 0xff)
		}
	}
	frame << [u8(0), 0]
	frame << body

	return frame
}
