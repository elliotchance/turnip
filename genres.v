module main

import term
import elliotchance.vsql.vsql

// Genre is a genre of the mixes. There is no table of them: they are the genres
// that the mixes have now.
struct Genre {
	// name is empty for the mixes that have no genre.
	name string
	// mixes is how many mixes have the genre.
	mixes int
	// listened is how many of those mixes have been listened to.
	listened int
	// size is the bytes of the files of those mixes.
	size i64
	love bool
}

// genre_filter is what the filter of genres can use.
const genre_filter = FilterSchema{
	fields:     {
		'name':     FieldKind.text
		'mixes':    FieldKind.number
		'listened': FieldKind.number
		'love':     FieldKind.text
	}
	any_fields: ['name']
}

// field returns the text of a field of the genre, as it's shown.
fn (g Genre) field(name string) string {
	return match name {
		'name' { g.name }
		'mixes' { g.mixes.str() }
		'listened' { g.listened.str() }
		'love' { love_text(g.love) }
		else { '' }
	}
}

// all_genres returns the genres of the mixes in the order of their names. The
// case of a genre is ignored, and the way it's written the most is its name.
fn all_genres(mut db vsql.Connection) ![]Genre {
	mut mixes := map[string]int{}
	mut written := map[string]map[string]int{}
	mut sizes := map[string]i64{}
	listened_to := listened_paths(mut db)!
	mut listened := map[string]int{}
	for row in db.query('SELECT path, genre, size FROM files')! {
		genre := row.get('GENRE')!
		name := string_or_empty(genre.is_null, genre.string_value()).trim_space()
		mixes[name.to_lower()]++
		sizes[name.to_lower()] += row.get('SIZE')!.int_value()
		if listened_to[row.get_string('PATH')!] {
			listened[name.to_lower()]++
		}
		written[name.to_lower()][name]++
	}

	// If a genre is loved is all that the table of genres is for.
	mut loved := map[string]bool{}
	for row in db.query('SELECT name, love FROM genres')! {
		loved[row.get_string('NAME')!.to_lower()] = is_loved(row.get('LOVE')!)
	}

	mut keys := mixes.keys()
	keys.sort()
	mut genres := []Genre{}
	for key in keys {
		mut name := key
		mut most := 0
		for way, count in written[key] {
			if count > most || (count == most && way < name) {
				name = way
				most = count
			}
		}
		genres << Genre{
			name:     name
			mixes:    mixes[key]
			size:     sizes[key]
			listened: listened[key]
			love:     loved[key]
		}
	}

	return genres
}

// find_genres returns the genres that match the filter, in the order of their
// names.
fn find_genres(db_path string, filter Filter) ![]Genre {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	return all_genres(mut db)!.filter(filter.matches(it))
}

// print_genres prints the names of the fields, then one genre per line, in
// columns.
fn print_genres(genres []Genre) {
	mut rows := [['', 'NAME', 'MIXES', 'LISTENED', 'SIZE']]
	for genre in genres {
		rows << [shown_love(genre.love), shown_genre(genre.name), genre.mixes.str(),
			genre.listened.str(), format_size(genre.size)]
	}
	print_table(rows, [2, 3, 4])
}

// no_genre is what is shown for the genre of the mixes that have none.
const no_genre = 'No genre'

// shown_genre is the name of a genre as it's printed, which is in italics (if
// the terminal can show that) for the mixes that have no genre.
fn shown_genre(name string) string {
	if name != '' {
		return name
	}

	return if term.can_show_color_on_stdout() { term.italic(no_genre) } else { no_genre }
}
