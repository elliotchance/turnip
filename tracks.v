module main

// Track is an artist and a title that is in the tracklist (the cue sheet) of
// one or more mixes.
struct Track {
	// id never changes, so it can be used to refer to the track later.
	id     string
	artist string
	title  string
	// version is the remix (or mix, edit and so on) of the title, see TrackName.
	version string
	// mixes is how many mixes have the track.
	mixes int
	love  bool
}

// track_filter is what the filter of tracks can use.
const track_filter = FilterSchema{
	fields:     {
		'id':      FieldKind.text
		'artist':  FieldKind.text
		'title':   FieldKind.text
		'version': FieldKind.text
		'mixes':   FieldKind.number
		'love':    FieldKind.text
	}
	any_fields: ['artist', 'title', 'version']
}

// field returns the text of a field of the track, as it's shown.
fn (t Track) field(name string) string {
	return match name {
		'id' { t.id }
		'artist' { t.artist }
		'title' { t.title }
		'version' { t.version }
		'mixes' { t.mixes.str() }
		'love' { love_text(t.love) }
		else { '' }
	}
}

// find_tracks returns the tracks in the database that match the filter, in the
// order of their artists and then titles (see sort_tracks).
fn find_tracks(db_path string, filter Filter) ![]Track {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	mut tracks := []Track{}
	for row in db.query('SELECT id, artist, title, version, mix_count, love FROM tracks ORDER BY id')! {
		track := Track{
			id:      row.get_string('ID')!
			artist:  string_or_empty(row.get('ARTIST')!.is_null, row.get('ARTIST')!.string_value())
			title:   string_or_empty(row.get('TITLE')!.is_null, row.get('TITLE')!.string_value())
			version: string_or_empty(row.get('VERSION')!.is_null, row.get('VERSION')!.string_value())
			mixes:   int(row.get('MIX_COUNT')!.int_value())
			love:    is_loved(row.get('LOVE')!)
		}
		if filter.matches(track) {
			tracks << track
		}
	}
	sort_tracks(mut tracks)

	return tracks
}

// print_tracks prints the names of the fields, then one track per line, in
// columns.
fn print_tracks(tracks []Track) {
	mut rows := [['', 'ID', 'ARTIST', 'TITLE', 'VERSION', 'MIXES']]
	for track in tracks {
		rows << [shown_love(track.love), track.id, shown_name(track.artist), shown_name(track.title),
			shown_version(track.version), track.mixes.str()]
	}
	print_table(rows, [5])
}

// sort_tracks sorts by artist and then title, without their case. The tracks
// that are the same in both stay in the order they were in.
fn sort_tracks(mut tracks []Track) {
	mut keys := []string{}
	for i, track in tracks {
		// The position keeps the order, as the sort isn't stable. \x01 sorts
		// before any character of a name.
		keys << '${track.artist.to_lower()}\x01${track.title.to_lower()}\x01${track.version.to_lower()}\x01${i:010}'
	}
	mut order := []int{len: tracks.len, init: index}
	order.sort_with_compare(fn [keys] (a &int, b &int) int {
		return compare_strings(keys[*a], keys[*b])
	})
	sorted := order.map(tracks[it])
	tracks = sorted.clone()
}

// TrackName is what the artist and title of a track in a cue sheet are split
// into.
struct TrackName {
	// artist and title are empty for one that isn't known, which is written as
	// "ID" in a cue sheet.
	artist string
	title  string
	// version is from the parentheses at the end of the title, such as
	// "Frank Dueffel Remix" of "Taurus (Frank Dueffel Remix)". It's empty for a
	// track that has no version, which is not the same as a version that isn't
	// known (see unknown_version).
	version string
	// notes is everything that was in square brackets, such as "Tune of the
	// Week". They are about the track in that mix, and not of the track.
	notes string
}

// track_name splits the artist and title of a track in a cue sheet.
fn track_name(artist string, title string) TrackName {
	clean_artist, artist_notes := take_square_brackets(artist)
	clean_title, title_notes := take_square_brackets(title)
	mut notes := artist_notes.clone()
	notes << title_notes

	mut name := clean_title
	mut version := ''
	if name.ends_with(')') {
		// The "(" that matches the last ")", as a version can have parentheses.
		mut depth := 0
		for i := name.len - 1; i >= 0; i-- {
			if name[i] == `)` {
				depth++
			} else if name[i] == `(` {
				depth--
				if depth == 0 {
					inside := name[i + 1..name.len - 1].trim_space()
					before := name[..i].trim_space()
					// A title that is only parentheses is still the title.
					if inside != '' && before != '' {
						version = inside
						name = before
					}
					break
				}
			}
		}
	}

	return TrackName{
		artist:  known_name(clean_artist)
		title:   known_name(name)
		version: version
		notes:   notes.join('; ')
	}
}

// known_name is empty for "ID", which is what an artist or a title that isn't
// known is written as.
fn known_name(name string) string {
	return if name.trim_space().to_lower() == 'id' { '' } else { name.trim_space() }
}

// unknown_version returns what follows the "ID" of a version that isn't known,
// such as " Remix" of "ID Remix" (a remix by an artist that isn't known). It's
// none for any other version. A version that isn't known is kept as it's
// written, because a track that has no version is not the same as it.
fn unknown_version(version string) ?string {
	lower := version.to_lower()
	if lower == 'id' || lower.starts_with('id ') {
		return version[2..]
	}

	return none
}

// shown_version is the version as it's printed, with the "ID" of one that isn't
// known in italics (if the terminal can show that).
fn shown_version(version string) string {
	rest := unknown_version(version) or { return version }

	return shown_name('') + rest
}

// take_square_brackets returns s without the parts that are in square brackets,
// and those parts.
fn take_square_brackets(s string) (string, []string) {
	mut rest := ''
	mut taken := []string{}
	mut i := 0
	for i < s.len {
		if s[i] == `[` {
			if end := s.index_after(']', i + 1) {
				inside := s[i + 1..end].trim_space()
				if inside != '' {
					taken << inside
				}
				rest += ' '
				i = end + 1
				continue
			}
		}
		rest += s[i..i + 1]
		i++
	}

	return rest.fields().join(' '), taken
}

// unknown_name is what is shown for an artist or a title that isn't known.
const unknown_name = 'ID'
