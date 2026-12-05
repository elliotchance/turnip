module main

import math

// Stats are the totals of everything in the database.
struct Stats {
mut:
	mixes     int
	seconds   f64
	bytes     i64
	artists   int
	groupings int
	genres    int
	// listened is how many of the mixes have been listened to, and listens is
	// how many times in all.
	listened int
	listens  int
}

fn library_stats(db_path string) !Stats {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	mut s := Stats{}
	mut artists := map[string]bool{}
	mut groupings := map[string]bool{}
	mut genres := map[string]bool{}
	mut paths := map[string]bool{}
	for row in db.query('SELECT path, artist, "GROUPING", genre, duration, size FROM mixes_data')! {
		s.mixes++
		s.seconds += row.get_f64('DURATION')!
		s.bytes += row.get('SIZE')!.int_value()
		paths[row.get_string('PATH')!] = true

		// The names are counted without their case, as search matches them.
		artist := row.get_string('ARTIST')!
		if artist != '' {
			artists[artist.to_lower()] = true
		}
		grouping := row.get_string('GROUPING')!
		if grouping != '' {
			groupings[grouping.to_lower()] = true
		}
		// Each of the genres of a mix is a genre (see split_genres).
		for genre in split_genres(row.get_string('GENRE')!) {
			genres[genre.to_lower()] = true
		}
	}
	s.artists = artists.len
	s.groupings = groupings.len
	s.genres = genres.len

	// Only the listens of the files that are still in the database.
	mut listened := map[string]bool{}
	for row in db.query('SELECT path FROM listened')! {
		path := row.get_string('PATH')!
		if paths[path] {
			s.listens++
			listened[path] = true
		}
	}
	s.listened = listened.len

	return s
}

fn print_stats(s Stats) {
	println('Mixes:      ${s.mixes}')
	println('Duration:   ${format_total_duration(s.seconds)}')
	println('Size:       ${format_size(s.bytes)}')
	println('Artists:    ${s.artists}')
	println('Groupings:  ${s.groupings}')
	println('Genres:     ${s.genres}')
	println('Listened:   ${s.listened} of ${s.mixes} mixes (${s.listens} listens)')
}

// format_total_duration is H:MM (rounded up to the next minute), with the days
// as well when it's more than one.
fn format_total_duration(seconds f64) string {
	minutes := int(math.ceil(seconds / 60))
	hours := format_duration(minutes)
	if minutes < 24 * 60 {
		return hours
	}

	return '${hours} (${f64(minutes) / (24 * 60):.1f} days)'
}

fn format_size(bytes i64) string {
	mut size := f64(bytes)
	for unit in ['bytes', 'KB', 'MB', 'GB'] {
		if size < 1024 {
			return if unit == 'bytes' { '${bytes} bytes' } else { '${size:.1f} ${unit}' }
		}
		size /= 1024
	}

	return '${size:.1f} TB'
}
