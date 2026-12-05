module main

import os
import time

// The tags of an MP4 file (.m4a, .m4b, .mp4) are items in moov/udta/meta/ilst.
// Each item is a box whose type is the tag (such as "©nam" for the title), with
// a "data" box of the value in it. The audio is in mdat, which moov points to
// by where it is in the file (the chunk offsets, stco and co64), so moov can
// only change size where the audio doesn't move or the offsets are changed too.
//
// Programs (such as iTunes) leave a "free" box (padding) after ilst, so a tag is
// usually written in place, which is only the bytes of moov.

// Mp4Box is a box of an MP4 file. A container has children, and anything else
// has its payload (what is after its header). head is the version and flags of
// a container that has them (meta), which come before its children.
struct Mp4Box {
mut:
	typ       string
	head      []u8
	container bool
	children  []Mp4Box
	payload   []u8
}

// mp4_containers are the boxes that have boxes in them, which are the ones on
// the way to the tags and to the chunk offsets.
const mp4_containers = ['moov', 'trak', 'mdia', 'minf', 'stbl', 'udta', 'meta', 'ilst']

// mp4_text_items are the fields of an audio file that are a text item of their
// own, with the type of the item.
const mp4_text_items = {
	'title':        mp4_name('nam')
	'artist':       mp4_name('ART')
	'album_artist': 'aART'
	'album':        mp4_name('alb')
	'genre':        mp4_name('gen')
	'composer':     mp4_name('wrt')
	'comment':      mp4_name('cmt')
	'grouping':     mp4_name('grp')
	'date':         mp4_name('day')
}

// mp4_name is the type of an item that starts with ©, such as "©nam", which is
// the byte 0xa9 (not the UTF-8 of ©).
fn mp4_name(rest string) string {
	mut b := [u8(0xa9)]
	b << rest.bytes()
	return b.bytestr()
}

// Mp4TopBox is a box at the top of a file, without what is in it.
struct Mp4TopBox {
	typ    string
	offset u64
	size   u64
}

// is_mp4 is if a file is an MP4 file, which starts with an ftyp box.
fn is_mp4(path string) bool {
	mut f := os.open(path) or { return false }
	defer {
		f.close()
	}
	header := f.read_bytes_at(8, 0)
	return header.len == 8 && header[4..8].bytestr() == 'ftyp'
}

// mp4_top_boxes are the boxes at the top of a file, which are read without
// reading what is in them (mdat is the audio).
fn mp4_top_boxes(path string) ![]Mp4TopBox {
	file_size := os.file_size(path)
	mut f := os.open(path)!
	defer {
		f.close()
	}
	mut boxes := []Mp4TopBox{}
	mut pos := u64(0)
	for pos + 8 <= file_size {
		header := f.read_bytes_at(16, pos)
		if header.len < 8 {
			break
		}
		mut size := u64(id3_be(header[..4]))
		if size == 1 {
			if header.len < 16 {
				return error('${path} has a box that can not be read')
			}
			size = mp4_u64(header[8..16])
		} else if size == 0 {
			size = file_size - pos
		}
		if size < 8 || pos + size > file_size {
			return error('${path} has a box that can not be read, so it is not changed')
		}
		boxes << Mp4TopBox{
			typ:    header[4..8].bytestr()
			offset: pos
			size:   size
		}
		pos += size
	}

	return boxes
}

fn mp4_u64(b []u8) u64 {
	mut n := u64(0)
	for c in b {
		n = n << 8 | u64(c)
	}
	return n
}

fn mp4_be32(n u64) []u8 {
	return [u8(n >> 24), u8(n >> 16), u8(n >> 8), u8(n)]
}

fn mp4_be64(n u64) []u8 {
	mut b := mp4_be32(n >> 32)
	b << mp4_be32(n & 0xffffffff)
	return b
}

// mp4_parse_boxes parses the boxes of data, going into the containers. It's an
// error if anything can't be read, so that what can't be read isn't written.
fn mp4_parse_boxes(data []u8) ![]Mp4Box {
	mut boxes := []Mp4Box{}
	mut pos := 0
	for pos < data.len {
		if pos + 8 > data.len {
			// Some files end a container with zeros.
			if data[pos..].all(it == 0) {
				break
			}
			return error('a box can not be read')
		}
		mut size := u64(id3_be(data[pos..pos + 4]))
		typ := data[pos + 4..pos + 8].bytestr()
		mut header_len := 8
		if size == 1 {
			if pos + 16 > data.len {
				return error('a box can not be read')
			}
			size = mp4_u64(data[pos + 8..pos + 16])
			header_len = 16
		} else if size == 0 {
			size = u64(data.len - pos)
		}
		if size < u64(header_len) || u64(pos) + size > u64(data.len) {
			if size == 0 || data[pos..].all(it == 0) {
				break
			}
			return error('the box ${typ} can not be read')
		}
		end := pos + int(size)
		mut box := Mp4Box{
			typ: typ
		}
		if typ in mp4_containers {
			box.container = true
			mut start := pos + header_len
			// meta is a full box (with a version and flags), but not in
			// QuickTime files, where hdlr comes first.
			if typ == 'meta' && end - start >= 8 && data[start + 4..start + 8].bytestr() != 'hdlr' {
				box.head = data[start..start + 4].clone()
				start += 4
			}
			box.children = mp4_parse_boxes(data[start..end]) or {
				return error('${typ}: ${err.msg()}')
			}
		} else {
			box.payload = data[pos + header_len..end].clone()
		}
		boxes << box
		pos = end
	}

	return boxes
}

// bytes is a box as it is in a file.
fn (b Mp4Box) bytes() []u8 {
	mut body := b.head.clone()
	if b.container {
		for child in b.children {
			body << child.bytes()
		}
	} else {
		body << b.payload
	}
	mut out := mp4_be32(u64(body.len + 8))
	out << b.typ.bytes()
	out << body
	return out
}

// child is the first child of a type, or none.
fn (b Mp4Box) child(typ string) ?Mp4Box {
	for child in b.children {
		if child.typ == typ {
			return child
		}
	}
	return none
}

// mp4_read_moov reads the moov box of a file, with where it is. It's an error
// for a file without one, or with a fragmented one (moof), which isn't written.
fn mp4_read_moov(path string) !(Mp4Box, Mp4TopBox, []Mp4TopBox) {
	tops := mp4_top_boxes(path)!
	mut moovs := tops.filter(it.typ == 'moov')
	if moovs.len != 1 {
		return error('${path} has ${moovs.len} moov boxes, so its tags can not be written')
	}
	if tops.any(it.typ == 'moof') {
		return error('${path} is a fragmented MP4 file, so its tags can not be written')
	}
	top := moovs[0]
	mut f := os.open(path)!
	defer {
		f.close()
	}
	data := f.read_bytes_at(int(top.size), top.offset)
	if u64(data.len) != top.size {
		return error('${path} is shorter than its moov box')
	}
	boxes := mp4_parse_boxes(data) or {
		return error('${path} has a moov box that can not be read (${err.msg()}), so it is not changed')
	}
	if boxes.len != 1 {
		return error('${path} has a moov box that can not be read, so it is not changed')
	}

	return boxes[0], top, tops
}

// mp4_items are the items of the tag (ilst) of moov, which is empty if it has
// none.
fn mp4_items(moov Mp4Box) []Mp4Box {
	udta := moov.child('udta') or { return [] }
	meta := udta.child('meta') or { return [] }
	ilst := meta.child('ilst') or { return [] }
	return ilst.children
}

// mp4_item_data is the value of an item: the payload of its first data box,
// after its type and locale.
fn mp4_item_data(item Mp4Box) ?[]u8 {
	boxes := mp4_parse_boxes(item.payload) or { return none }
	for box in boxes {
		if box.typ == 'data' && box.payload.len >= 8 {
			return box.payload[8..].clone()
		}
	}
	return none
}

// mp4_item_texts are the values of an item that is text: one for each of its
// data boxes. ffprobe only reports the first.
fn mp4_item_texts(item Mp4Box) []string {
	boxes := mp4_parse_boxes(item.payload) or { return [] }
	mut texts := []string{}
	for box in boxes {
		if box.typ == 'data' && box.payload.len >= 8 {
			text := box.payload[8..].bytestr().trim_space()
			if text != '' {
				texts << text
			}
		}
	}

	return texts
}

// mp4_text_values are the values of the first item of a type (such as the
// genre) of the tag of an MP4 file, which is empty if it doesn't have one (or
// can't be read).
fn mp4_text_values(path string, typ string) []string {
	moov, _, _ := mp4_read_moov(path) or { return [] }
	for item in mp4_items(moov) {
		if item.typ == typ {
			return mp4_item_texts(item)
		}
	}

	return []
}

// mp4_text_item is an item of text that has values, each in a data box of its
// own.
fn mp4_text_item(typ string, values []string) Mp4Box {
	mut payload := []u8{}
	for value in values {
		mut data := mp4_be32(1)
		data << [u8(0), 0, 0, 0]
		data << value.bytes()
		payload << Mp4Box{
			typ:     'data'
			payload: data
		}.bytes()
	}

	return Mp4Box{
		typ:     typ
		payload: payload
	}
}

// mp4_item is an item of a value, of a type of data (1 is UTF-8 text, 0 is
// binary such as trkn, 13 a JPEG and 14 a PNG).
fn mp4_item(typ string, data_type int, value []u8) Mp4Box {
	mut data := mp4_be32(u64(data_type))
	data << [u8(0), 0, 0, 0]
	data << value
	return Mp4Box{
		typ:     typ
		payload: Mp4Box{
			typ:     'data'
			payload: data
		}.bytes()
	}
}

// mp4_put is the items with an item in place of the first one of its type, or
// after the other items if there is none. Any more of the type are left out,
// and all of them are if the item is none.
fn mp4_put(items []Mp4Box, typ string, item ?Mp4Box) []Mp4Box {
	mut result := []Mp4Box{}
	mut put := item == none
	for it in items {
		if it.typ != typ {
			result << it
		} else if !put {
			result << item or { it }
			put = true
		}
	}
	if !put {
		if new := item {
			result << new
		}
	}
	return result
}

// mp4_number_total is the number and the total of a trkn or disk item, which
// are 0 when it doesn't have them.
fn mp4_number_total(items []Mp4Box, typ string) (int, int) {
	for item in items {
		if item.typ == typ {
			data := mp4_item_data(item) or { return 0, 0 }
			if data.len >= 6 {
				return id3_be(data[2..4]), id3_be(data[4..6])
			}
			return 0, 0
		}
	}
	return 0, 0
}

// mp4_number is a track or disc number (or total) as it is written, which is 0
// for none.
fn mp4_number(field string, value string) !int {
	v := value.trim_space()
	if v == '' {
		return 0
	}
	if !v.bytes().all(it.is_digit()) || v.len > 5 || v.int() > 65535 {
		return error('"${value}" is not a number for ${field}')
	}
	return v.int()
}

// mp4_set_field is the items with a field set to a value, or without the field
// if the value is empty.
fn mp4_set_field(items []Mp4Box, field string, value string) ![]Mp4Box {
	// The genres as one value, as it is (see genre_file_value).
	if field == 'genre_text' {
		typ := mp4_text_items['genre']
		text := value.trim_space()
		result := mp4_put(items, typ, if text == '' { none } else { mp4_text_item(typ, [text]) })
		return mp4_put(result, 'gnre', none)
	}
	if field in mp4_text_items {
		if field == 'date' && value != '' {
			check_date(value)!
		}
		typ := mp4_text_items[field]
		// Each genre is a value of its own (see split_genres), which is a data
		// box of the item.
		values := if field == 'genre' { split_genres(value) } else { [value] }
		mut result := mp4_put(items, typ, if value == '' || values.len == 0 {
			none
		} else {
			mp4_text_item(typ, values)
		})
		// A genre can also be the number of an ID3 genre (gnre), which would
		// be read as well.
		if field == 'genre' {
			result = mp4_put(result, 'gnre', none)
		}
		return result
	}
	match field {
		'track_number', 'track_total', 'disc_number', 'disc_total' {
			// The number and the total are one item, so the other one is kept
			// as the file has it. A number can be set with its total ("5/12").
			typ := if field.starts_with('track') { 'trkn' } else { 'disk' }
			mut number, mut total := mp4_number_total(items, typ)
			if field.ends_with('_total') {
				if value.contains('/') {
					return error('"${value}" is not a value for ${field}')
				}
				total = mp4_number(field, value)!
			} else if value.contains('/') {
				n, t := split_number_total(value)
				number = mp4_number(field, n)!
				total = mp4_number(field, t)!
			} else {
				number = mp4_number(field, value)!
			}
			if number == 0 && total == 0 {
				return mp4_put(items, typ, none)
			}
			mut data := [u8(0), 0]
			data << mp4_be32(u64(number))[2..]
			data << mp4_be32(u64(total))[2..]
			if typ == 'trkn' {
				data << [u8(0), 0]
			}
			return mp4_put(items, typ, mp4_item(typ, 0, data))
		}
		'cover' {
			// The value is the file of the image (see cover_image), which is
			// the only cover of the file. Empty removes it.
			if value == '' {
				return mp4_put(items, 'covr', none)
			}
			image := os.read_bytes(value)!
			mime := image_mime_type(image)!
			return mp4_put(items, 'covr', mp4_item('covr', if mime == 'image/png' {
				14
			} else {
				13
			}, image))
		}
		else {
			return error('${field} can not be written to an MP4 file')
		}
	}
}

// mp4_with_items is moov with the items of its tag, which makes udta, meta and
// ilst if it doesn't have them.
fn mp4_with_items(moov Mp4Box, items []Mp4Box) Mp4Box {
	mut new_moov := moov
	mut udta := moov.child('udta') or {
		Mp4Box{
			typ:       'udta'
			container: true
		}
	}
	mut meta := udta.child('meta') or {
		Mp4Box{
			typ:       'meta'
			container: true
			head:      [u8(0), 0, 0, 0]
			children:  [mp4_hdlr()]
		}
	}
	ilst := Mp4Box{
		typ:       'ilst'
		container: true
		children:  items
	}
	meta.children = mp4_replace(meta.children, ilst)
	udta.children = mp4_replace(udta.children, meta)
	new_moov.children = mp4_replace(moov.children, udta)
	return new_moov
}

// mp4_hdlr is the handler of a meta box of tags (as iTunes writes it).
fn mp4_hdlr() Mp4Box {
	mut payload := []u8{len: 8}
	payload << 'mdirappl'.bytes()
	payload << []u8{len: 9}
	return Mp4Box{
		typ:     'hdlr'
		payload: payload
	}
}

// mp4_replace is the boxes with a box in place of the first one of its type, or
// after them if there is none.
fn mp4_replace(boxes []Mp4Box, box Mp4Box) []Mp4Box {
	mut result := boxes.clone()
	for i, b in result {
		if b.typ == box.typ {
			result[i] = box
			return result
		}
	}
	result << box
	return result
}

// mp4_with_padding is moov with the padding (free) in its meta or udta made
// larger or smaller by delta bytes, if it has some that can be. It's none if it
// can't, as a box is at least 8 bytes.
fn mp4_with_padding(moov Mp4Box, delta int) ?Mp4Box {
	mut new_moov := moov
	mut udta := moov.child('udta')?
	mut meta := udta.child('meta')?
	meta.children = meta.children.clone()
	udta.children = udta.children.clone()
	for i, child in meta.children {
		if child.typ in ['free', 'skip'] && child.payload.len + delta >= 0 {
			meta.children[i] = Mp4Box{
				typ:     child.typ
				payload: []u8{len: child.payload.len + delta}
			}
			udta.children = mp4_replace(udta.children, meta)
			new_moov.children = mp4_replace(moov.children, udta)
			return new_moov
		}
	}
	for i, child in udta.children {
		if child.typ in ['free', 'skip'] && child.payload.len + delta >= 0 {
			udta.children[i] = Mp4Box{
				typ:     child.typ
				payload: []u8{len: child.payload.len + delta}
			}
			new_moov.children = mp4_replace(moov.children, udta)
			return new_moov
		}
	}
	return none
}

// mp4_with_padding_added is moov with padding (free) after its tag, so that the
// next change doesn't have to write the whole file again.
fn mp4_with_padding_added(moov Mp4Box, size int) Mp4Box {
	mut new_moov := moov
	mut udta := moov.child('udta') or { return moov }
	mut meta := udta.child('meta') or { return moov }
	meta.children = meta.children.clone()
	meta.children << Mp4Box{
		typ:     'free'
		payload: []u8{len: size - 8}
	}
	udta.children = mp4_replace(udta.children, meta)
	new_moov.children = mp4_replace(moov.children, udta)
	return new_moov
}

// mp4_shift_offsets is moov with the chunk offsets (stco and co64) that are at
// or after from moved by shift bytes, as the audio moves when moov changes
// size before it.
fn mp4_shift_offsets(box Mp4Box, from u64, shift i64) !Mp4Box {
	mut b := box
	if b.container {
		mut children := []Mp4Box{}
		for child in box.children {
			children << mp4_shift_offsets(child, from, shift)!
		}
		b.children = children
		return b
	}
	if b.typ != 'stco' && b.typ != 'co64' {
		return b
	}
	if b.payload.len < 8 {
		return error('${b.typ} can not be read')
	}
	count := id3_be(b.payload[4..8])
	width := if b.typ == 'stco' { 4 } else { 8 }
	if b.payload.len < 8 + count * width {
		return error('${b.typ} can not be read')
	}
	mut payload := b.payload.clone()
	for i in 0 .. count {
		at := 8 + i * width
		offset := mp4_u64(payload[at..at + width])
		if offset < from {
			continue
		}
		moved := u64(i64(offset) + shift)
		if width == 4 {
			if moved > 0xffffffff {
				return error('the audio would be too far into the file for stco')
			}
			bytes := mp4_be32(moved)
			for j in 0 .. 4 {
				payload[at + j] = bytes[j]
			}
		} else {
			bytes := mp4_be64(moved)
			for j in 0 .. 8 {
				payload[at + j] = bytes[j]
			}
		}
	}
	b.payload = payload
	return b
}

// mp4_write_fields sets fields (of id3_fields) of an MP4 file in its tag, in
// one write. Only the items of those fields are changed, so the items that
// turnip doesn't know are kept. A field with an empty value is removed. The
// file is not changed at all if any of the fields can't be written.
//
// It's written in place when it can be: when moov stays the same size (using
// the padding that it has), or when there is nothing but padding after it.
// Otherwise the whole file is written again, with padding for the next time,
// to a file beside it that then replaces it.
fn mp4_write_fields(path string, sets []SetArg) ! {
	moov, top, tops := mp4_read_moov(path)!
	mut items := mp4_items(moov)
	for set in sets {
		items = mp4_set_field(items, set.field, set.value)!
	}
	// After all of them, so that a number and its total can be set or removed
	// together.
	for typ, name in {
		'trkn': 'track'
		'disk': 'disc'
	} {
		number, total := mp4_number_total(items, typ)
		if number == 0 && total != 0 {
			return error('a ${name} total needs a ${name} number')
		}
	}

	mut new_moov := mp4_with_items(moov, items)
	mut bytes := new_moov.bytes()
	delta := bytes.len - int(top.size)
	if delta != 0 {
		if padded := mp4_with_padding(new_moov, -delta) {
			new_moov = padded
			bytes = new_moov.bytes()
		}
	}

	// The padding after moov at the top, which can be used too.
	mut room := top.size
	mut at_end := true
	for t in tops {
		if t.offset < top.offset + top.size {
			continue
		}
		if t.typ in ['free', 'skip'] && at_end {
			room += t.size
		} else {
			at_end = false
			break
		}
	}
	end_of_room := top.offset + room

	if u64(bytes.len) == top.size || u64(bytes.len) == room || u64(bytes.len) + 8 <= room
		|| at_end {
		mut out := os.open_file(path, 'r+')!
		out.write_to(top.offset, bytes) or {
			out.close()
			return err
		}
		if at_end {
			// Nothing is after it, so the file ends with it. (Not os.truncate,
			// which empties the file first.)
			code := C.ftruncate(out.fd, i64(top.offset) + i64(bytes.len))
			out.close()
			if code != 0 {
				return error('${path} could not be made shorter')
			}
			return
		}
		defer {
			out.close()
		}
		if u64(bytes.len) < room {
			mut padding := mp4_be32(room - u64(bytes.len))
			padding << 'free'.bytes()
			padding << []u8{len: int(room - u64(bytes.len)) - 8}
			out.write_to(top.offset + u64(bytes.len), padding)!
		}
		return
	}

	// moov is larger than the room that it has, so the audio after it moves.
	// The padding after moov at the top is left out, as moov has its own.
	new_moov = mp4_with_padding_added(new_moov, id3_padding)
	shift := i64(new_moov.bytes().len) - i64(room)
	new_moov = mp4_shift_offsets(new_moov, end_of_room, shift)!
	bytes = new_moov.bytes()

	// It has what is before moov, moov, and all of what is after its room.
	size := top.offset + u64(bytes.len) + os.file_size(path) - end_of_room
	temp := '${path}.turnip-${os.getpid()}'
	mut out := os.create(temp)!
	mp4_copy_with_moov(mut out, path, top.offset, bytes, end_of_room) or {
		out.close()
		os.rm(temp) or {}
		return err
	}
	replace_with_written(mut out, temp, path, size)!
}

// mp4_copy_with_moov writes what is before moov in a file, then moov, then what
// is after from.
fn mp4_copy_with_moov(mut out os.File, path string, moov_offset u64, moov []u8, from u64) ! {
	mut f := os.open(path)!
	defer {
		f.close()
	}
	mp4_copy_range(mut out, f, 0, moov_offset)!
	write_all(mut out, moov)!
	mp4_copy_range(mut out, f, from, os.file_size(path))!
}

fn mp4_copy_range(mut out os.File, f os.File, from u64, to u64) ! {
	mut pos := from
	for pos < to {
		n := if to - pos < 1024 * 1024 { int(to - pos) } else { 1024 * 1024 }
		chunk := f.read_bytes_at(n, pos)
		if chunk.len == 0 {
			return error('the file is shorter than it was')
		}
		write_all(mut out, chunk)!
		pos += u64(chunk.len)
	}
}

// mp4_picture is the image of the cover (covr) of an MP4 file, which is the
// cover art that ffmpeg would find first, without reading the audio. It's none
// for a file without one.
fn mp4_picture(path string) ?[]u8 {
	if !is_mp4(path) {
		return none
	}
	moov, _, _ := mp4_read_moov(path) or { return none }
	for item in mp4_items(moov) {
		if item.typ == 'covr' {
			return mp4_item_data(item)
		}
	}
	return none
}

// write_tag_fields writes fields (of id3_fields) to the tag of an audio file,
// which is an ID3v2 tag (MP3) or the items of an MP4 file (M4A).
fn write_tag_fields(path string, sets []SetArg) ! {
	sw := time.new_stopwatch()
	if is_mp4(path) {
		mp4_write_fields(path, sets)!
	} else {
		id3_write_fields(path, sets)!
	}
	log_file('tags', path, sw.elapsed())
}
