module main

import math

// TracklistEntry is a track in the tracklist of a mix.
struct TracklistEntry {
	mix Mix
	// number is the position in the tracklist, from 1.
	number int
	track  Track
	// start is where the track starts in the mix, and length is how long it is.
	// Both are in seconds.
	start  int
	length int
	// notes is what was in square brackets in the cue sheet.
	notes string
	// love is of the track in this mix, and not of the track in every mix.
	love bool
}

// id is the ID of the mix and the position in its tracklist, such as
// "787bdc1d-1".
fn (e TracklistEntry) id() string {
	return '${e.mix.id}-${e.number}'
}

// tracklist_filter is what the filter of tracklists can use. An entry has its
// own ID, track number, artist and title, so those of its mix are "mix_id",
// "mix_artist" and "mix" (there is no need for its track number). The other
// fields of the mix have the same names as they do for mixes.
const tracklist_filter = FilterSchema{
	fields:     {
		'id':         FieldKind.text
		'track':      FieldKind.number
		'artist':     FieldKind.text
		'title':      FieldKind.text
		'version':    FieldKind.text
		'start':      FieldKind.short_duration
		'length':     FieldKind.short_duration
		'notes':      FieldKind.text
		'love':       FieldKind.text
		'track_id':   FieldKind.text
		'mix_id':     FieldKind.text
		'mix':        FieldKind.text
		'mix_artist': FieldKind.text
		'grouping':   FieldKind.text
		'album':      FieldKind.text
		'date':       FieldKind.date
		'genre':      FieldKind.text
		'duration':   FieldKind.duration
		'listened':   FieldKind.date
		'path':       FieldKind.text
	}
	any_fields: ['artist', 'title', 'version', 'notes']
}

// field returns the text of a field of the entry, as it's shown.
fn (e TracklistEntry) field(name string) string {
	return match name {
		'id' { e.id() }
		'track' { e.number.str() }
		'artist' { e.track.artist }
		'title' { e.track.title }
		'version' { e.track.version }
		'start' { format_short_duration(e.start) }
		'length' { format_short_duration(e.length) }
		'notes' { e.notes }
		'love' { love_text(e.love) }
		'track_id' { e.track.id }
		'mix_id' { e.mix.id }
		'mix' { e.mix.title }
		'mix_artist' { e.mix.artist }
		else { e.mix.field(name) }
	}
}

// find_tracklists returns the entries of the tracklists that match the filter.
// They are in the order of their mixes (see find_mixes), and then as they are
// played.
fn find_tracklists(db_path string, filter Filter) ![]TracklistEntry {
	mixes := find_mixes(db_path, Filter{ kind: .all })!

	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	mut tracks := map[string]Track{}
	for row in db.query('SELECT id, artist, title, version, mix_count FROM tracks')! {
		id := row.get_string('ID')!
		tracks[id] = Track{
			id:      id
			artist:  string_or_empty(row.get('ARTIST')!.is_null, row.get('ARTIST')!.string_value())
			title:   string_or_empty(row.get('TITLE')!.is_null, row.get('TITLE')!.string_value())
			version: string_or_empty(row.get('VERSION')!.is_null, row.get('VERSION')!.string_value())
			mixes:   int(row.get('MIX_COUNT')!.int_value())
		}
	}

	mut mix_by_path := map[string]Mix{}
	for mix in mixes {
		mix_by_path[mix.path] = mix
	}
	mut by_path := map[string][]TracklistEntry{}
	for row in db.query('SELECT path, track, track_id, start_seconds, length_seconds, notes, love
		FROM tracklists ORDER BY path, track')! {
		path := row.get_string('PATH')!
		// The tracklist of a file that's no longer in the database.
		if path !in mix_by_path {
			continue
		}
		length := row.get('LENGTH_SECONDS')!
		entry := TracklistEntry{
			mix:    mix_by_path[path]
			number: row.get_int('TRACK')!
			track:  tracks[row.get_string('TRACK_ID')!]
			start:  int(row.get_f64('START_SECONDS')!)
			length: if length.is_null { 0 } else { int(math.round(length.f64_value())) }
			notes:  string_or_empty(row.get('NOTES')!.is_null, row.get('NOTES')!.string_value())
			love:   is_loved(row.get('LOVE')!)
		}
		if filter.matches(entry) {
			by_path[path] << entry
		}
	}

	mut entries := []TracklistEntry{}
	for mix in mixes {
		entries << by_path[mix.path]
	}

	return entries
}

// print_tracklists prints the names of the fields, then one entry per line, in
// columns.
fn print_tracklists(entries []TracklistEntry) {
	mut rows := [['', 'ID', 'ARTIST', 'TITLE', 'VERSION', 'LENGTH', 'NOTES']]
	for entry in entries {
		rows << [shown_love(entry.love), entry.id(), shown_name(entry.track.artist),
			shown_name(entry.track.title), shown_version(entry.track.version),
			format_short_duration(entry.length), entry.notes]
	}
	print_table(rows, [5])
}

// format_short_duration is M:SS, or H:MM:SS from an hour.
fn format_short_duration(seconds int) string {
	if seconds < 3600 {
		return '${seconds / 60}:${seconds % 60:02}'
	}

	return '${seconds / 3600}:${seconds % 3600 / 60:02}:${seconds % 60:02}'
}
