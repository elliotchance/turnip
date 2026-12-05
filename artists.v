module main

// Artist is an artist of a mix or of a track.
struct Artist {
	name string
	// mixes and tracks are how many of each have the artist.
	mixes  int
	tracks int
	notes  string
	love   bool
}

// artist_filter is what the filter of artists can use.
const artist_filter = FilterSchema{
	fields:     {
		'name':   FieldKind.text
		'mixes':  FieldKind.number
		'tracks': FieldKind.number
		'notes':  FieldKind.text
		'love':   FieldKind.text
	}
	any_fields: ['name', 'notes']
}

// field returns the text of a field of the artist, as it's shown.
fn (a Artist) field(name string) string {
	return match name {
		'name' { a.name }
		'mixes' { a.mixes.str() }
		'tracks' { a.tracks.str() }
		'notes' { a.notes }
		'love' { love_text(a.love) }
		else { '' }
	}
}

// find_artists returns the artists in the database that match the filter, in
// the order of their names.
fn find_artists(db_path string, filter Filter) ![]Artist {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	mut artists := []Artist{}
	for row in db.query('SELECT name, mix_count, track_count, notes, love FROM artists')! {
		artist := Artist{
			name:   row.get_string('NAME')!
			mixes:  int(row.get('MIX_COUNT')!.int_value())
			tracks: int(row.get('TRACK_COUNT')!.int_value())
			notes:  string_or_empty(row.get('NOTES')!.is_null, row.get('NOTES')!.string_value())
			love:   is_loved(row.get('LOVE')!)
		}
		if filter.matches(artist) {
			artists << artist
		}
	}
	artists.sort_with_compare(fn (a &Artist, b &Artist) int {
		return compare_strings(a.name.to_lower(), b.name.to_lower())
	})

	return artists
}

// print_artists prints the names of the fields, then one artist per line, in
// columns.
fn print_artists(artists []Artist) {
	mut rows := [['', 'NAME', 'MIXES', 'TRACKS', 'NOTES']]
	for artist in artists {
		rows << [shown_love(artist.love), artist.name, artist.mixes.str(), artist.tracks.str(),
			artist.notes]
	}
	print_table(rows, [2, 3])
}
