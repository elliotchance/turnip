module main

import math
import term
import time

// Mix is what search shows for each match. It describes the mix rather than the
// file that it's in.
struct Mix {
	id       string
	grouping string
	track    string
	// track_total is how many tracks the file says there are where it's track is
	// from (which is not how many tracks the mix has), and disc_total is the
	// same for its disc.
	track_total string
	disc        string
	disc_total  string
	artist      string
	title       string
	date        string
	genre       string
	// minutes is the duration, rounded up to the next minute.
	minutes int
	// tracks is how many tracks it has, or empty if it has no cue sheet.
	tracks string
	// listened is the local date it was last listened to, or empty if it never
	// was.
	listened string
	// These are not shown, but they can be used in the filter (and album in the
	// order).
	album    string
	comment  string
	composer string
	path     string
	// cover is the ID of its cover art, or empty if it has none.
	cover string
	love  bool
}

// mix_filter is what the filter of mixes can use.
const mix_filter = FilterSchema{
	fields:     {
		'id':          FieldKind.text
		'grouping':    FieldKind.text
		'track':       FieldKind.number
		'track_total': FieldKind.number
		'disc':        FieldKind.number
		'disc_total':  FieldKind.number
		'artist':      FieldKind.text
		'title':       FieldKind.text
		'album':       FieldKind.text
		'date':        FieldKind.date
		'genre':       FieldKind.text
		'duration':    FieldKind.duration
		'tracks':      FieldKind.number
		'listened':    FieldKind.date
		'comment':     FieldKind.text
		'composer':    FieldKind.text
		'path':        FieldKind.text
		'cover':       FieldKind.text
		'love':        FieldKind.text
	}
	any_fields: ['grouping', 'artist', 'title', 'album', 'date', 'genre', 'comment', 'composer']
}

// field returns the text of a field of the mix, as it's shown.
fn (m Mix) field(name string) string {
	return match name {
		'id' { m.id }
		'grouping' { m.grouping }
		'track' { m.track }
		'track_total' { m.track_total }
		'disc' { m.disc }
		'disc_total' { m.disc_total }
		'artist' { m.artist }
		'title' { m.title }
		'album' { m.album }
		'date' { m.date }
		'genre' { m.genre }
		'duration' { format_duration(m.minutes) }
		'tracks' { m.tracks }
		'listened' { m.listened }
		'comment' { m.comment }
		'composer' { m.composer }
		'path' { m.path }
		'cover' { m.cover }
		'love' { love_text(m.love) }
		else { '' }
	}
}

// find_mixes returns the mixes in the database that match the filter, ordered by
// grouping, date, track number, album and then title. The mixes without a
// grouping are last.
fn find_mixes(db_path string, filter Filter) ![]Mix {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	// The last time each file was listened to. The timestamps are in an order
	// that also sorts as text.
	mut last_listened := map[string]string{}
	for row in db.query('SELECT path, listened_at FROM listened')! {
		path := row.get_string('PATH')!
		listened_at := row.get('LISTENED_AT')!.str()
		if listened_at > last_listened[path] {
			last_listened[path] = listened_at
		}
	}

	mut mixes := []Mix{}
	for row in db.query('SELECT path, id, content_group, track, artist, title, album, release_date, genre,
		duration, comment, composer, track_count, cover_id, love, track_total, disc, disc_total FROM files ORDER BY path')! {
		mix := Mix{
			id:          row.get_string('ID')!
			grouping:    string_or_empty(row.get('CONTENT_GROUP')!.is_null, row.get('CONTENT_GROUP')!.string_value())
			track:       string_or_empty(row.get('TRACK')!.is_null, row.get('TRACK')!.string_value())
			artist:      string_or_empty(row.get('ARTIST')!.is_null, row.get('ARTIST')!.string_value())
			title:       string_or_empty(row.get('TITLE')!.is_null, row.get('TITLE')!.string_value())
			album:       string_or_empty(row.get('ALBUM')!.is_null, row.get('ALBUM')!.string_value())
			date:        string_or_empty(row.get('RELEASE_DATE')!.is_null, row.get('RELEASE_DATE')!.string_value())
			genre:       string_or_empty(row.get('GENRE')!.is_null, row.get('GENRE')!.string_value())
			minutes:     int(math.ceil(row.get_f64('DURATION')! / 60))
			tracks:      string_or_empty(row.get('TRACK_COUNT')!.is_null, row.get('TRACK_COUNT')!.str())
			listened:    format_listened(last_listened[row.get_string('PATH')!])
			comment:     string_or_empty(row.get('COMMENT')!.is_null, row.get('COMMENT')!.string_value())
			composer:    string_or_empty(row.get('COMPOSER')!.is_null, row.get('COMPOSER')!.string_value())
			path:        row.get_string('PATH')!
			cover:       string_or_empty(row.get('COVER_ID')!.is_null, row.get('COVER_ID')!.string_value())
			love:        is_loved(row.get('LOVE')!)
			track_total: string_or_empty(row.get('TRACK_TOTAL')!.is_null, row.get('TRACK_TOTAL')!.string_value())
			disc:        string_or_empty(row.get('DISC')!.is_null, row.get('DISC')!.string_value())
			disc_total:  string_or_empty(row.get('DISC_TOTAL')!.is_null, row.get('DISC_TOTAL')!.string_value())
		}
		if filter.matches(mix) {
			mixes << mix
		}
	}

	// Not in SQL, so that the case of a name doesn't decide where it goes and the
	// track numbers are compared as numbers.
	mixes.sort_with_compare(fn (a &Mix, b &Mix) int {
		if (a.grouping == '') != (b.grouping == '') {
			return if a.grouping == '' { 1 } else { -1 }
		}
		by_grouping := compare_strings(a.grouping.to_lower(), b.grouping.to_lower())
		if by_grouping != 0 {
			return by_grouping
		}
		by_date := compare_strings(a.date, b.date)
		if by_date != 0 {
			return by_date
		}
		// int() stops at the "/" of a track like "3/12".
		if a.track.int() != b.track.int() {
			return if a.track.int() < b.track.int() { -1 } else { 1 }
		}
		by_album := compare_strings(a.album.to_lower(), b.album.to_lower())
		if by_album != 0 {
			return by_album
		}
		return compare_strings(a.title.to_lower(), b.title.to_lower())
	})

	return mixes
}

fn string_or_empty(is_null bool, s string) string {
	return if is_null { '' } else { s }
}

// print_mixes prints the names of the fields, then one mix per line, in columns.
fn print_mixes(mixes []Mix) {
	mut rows := [
		['', 'ID', 'GROUPING', 'TRACK', 'ARTIST', 'TITLE', 'DATE', 'GENRE', 'DURATION', 'TRACKS',
			'LISTENED'],
	]
	for mix in mixes {
		rows << [shown_love(mix.love), mix.id, mix.grouping, mix.track, shown_name(mix.artist),
			mix.title, mix.date, mix.genre, format_duration(mix.minutes), mix.tracks, mix.listened]
	}
	print_table(rows, [8, 9])
}

// print_table prints rows in columns that are as wide as their widest value.
// The first row is the names of the columns.
fn print_table(rows [][]string, right_aligned []int) {
	mut widths := []int{len: rows[0].len}
	for row in rows {
		for i, cell in row {
			width := visible_length(cell)
			if width > widths[i] {
				widths[i] = width
			}
		}
	}

	for row in rows {
		mut line := ''
		for i, cell in row {
			padding := ' '.repeat(widths[i] - visible_length(cell))
			line += if i in right_aligned { padding + cell } else { cell + padding }
			line += '  '
		}
		println(line.trim_right(' '))
	}
}

// shown_name is an artist or a title as it's printed, which is "ID" in italics
// (if the terminal can show that) for one that isn't known.
fn shown_name(name string) string {
	if name != '' {
		return name
	}

	return if term.can_show_color_on_stdout() {
		term.italic(unknown_name)
	} else {
		unknown_name
	}
}

// visible_length is how many columns of the terminal a cell takes, which is
// without the escape sequences of its style.
fn visible_length(cell string) int {
	mut plain := ''
	mut i := 0
	for i < cell.len {
		if cell[i] == 0x1b {
			end := cell.index_after('m', i) or { cell.len - 1 }
			i = end + 1
			continue
		}
		plain += cell[i..i + 1]
		i++
	}

	return utf8_str_visible_length(plain)
}

// format_listened is the local date of a UTC timestamp from the database.
fn format_listened(utc string) string {
	if utc == '' {
		return ''
	}
	t := time.parse(utc.all_before('.').replace('T', ' ')) or { return utc }

	return t.utc_to_local().custom_format('YYYY-MM-DD')
}

// format_duration is H:MM.
fn format_duration(minutes int) string {
	return '${minutes / 60}:${minutes % 60:02}'
}
