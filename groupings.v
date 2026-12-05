module main

import term

// Grouping is a grouping of mixes, such as the episodes of a radio show.
struct Grouping {
	// name is empty for the mixes that have no grouping.
	name string
	// earliest and latest are the first and last dates of the mixes.
	earliest string
	latest   string
	// mixes is how many mixes have the grouping, and tracks is how many tracks
	// are in the tracklists of those.
	mixes  int
	tracks int
	notes  string
	// listened is how many of the mixes have been listened to. It's not kept in
	// the database, as a listen isn't from a sync.
	listened int
	// size is the bytes of the files of the mixes.
	size i64
	// cover is the ID of its cover art, or empty if it has none.
	cover string
	love  bool
}

// grouping_filter is what the filter of groupings can use.
const grouping_filter = FilterSchema{
	fields:     {
		'name':     FieldKind.text
		'earliest': FieldKind.date
		'latest':   FieldKind.date
		'mixes':    FieldKind.number
		'tracks':   FieldKind.number
		'listened': FieldKind.number
		'notes':    FieldKind.text
		'love':     FieldKind.text
	}
	any_fields: ['name', 'notes']
}

// field returns the text of a field of the grouping, as it's shown.
fn (a Grouping) field(name string) string {
	return match name {
		'name' { a.name }
		'earliest' { a.earliest }
		'latest' { a.latest }
		'mixes' { a.mixes.str() }
		'tracks' { a.tracks.str() }
		'listened' { a.listened.str() }
		'notes' { a.notes }
		'love' { love_text(a.love) }
		else { '' }
	}
}

// find_groupings returns the groupings in the database that match the filter, in
// the order of their names.
fn find_groupings(db_path string, filter Filter) ![]Grouping {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	listened_to := listened_paths(mut db)!
	mut listened := map[string]int{}
	for row in db.query('SELECT path, content_group FROM files')! {
		if listened_to[row.get_string('PATH')!] {
			content_group := row.get('CONTENT_GROUP')!
			listened[string_or_empty(content_group.is_null, content_group.string_value()).to_lower()]++
		}
	}

	mut groupings := []Grouping{}
	for row in db.query('SELECT name, earliest_date, latest_date, mix_count, track_count, total_size, notes, cover_id, love FROM groupings')! {
		grouping := Grouping{
			name:     row.get_string('NAME')!
			earliest: string_or_empty(row.get('EARLIEST_DATE')!.is_null, row.get('EARLIEST_DATE')!.string_value())
			latest:   string_or_empty(row.get('LATEST_DATE')!.is_null, row.get('LATEST_DATE')!.string_value())
			mixes:    int(row.get('MIX_COUNT')!.int_value())
			tracks:   int(row.get('TRACK_COUNT')!.int_value())
			size:     row.get('TOTAL_SIZE')!.int_value()
			listened: listened[row.get_string('NAME')!.to_lower()]
			notes:    string_or_empty(row.get('NOTES')!.is_null, row.get('NOTES')!.string_value())
			cover:    string_or_empty(row.get('COVER_ID')!.is_null, row.get('COVER_ID')!.string_value())
			love:     is_loved(row.get('LOVE')!)
		}
		if filter.matches(grouping) {
			groupings << grouping
		}
	}
	groupings.sort_with_compare(fn (a &Grouping, b &Grouping) int {
		return compare_strings(a.name.to_lower(), b.name.to_lower())
	})

	return groupings
}

// print_groupings prints the names of the fields, then one grouping per line, in
// columns.
fn print_groupings(groupings []Grouping) {
	mut rows := [['', 'NAME', 'EARLIEST', 'LATEST', 'MIXES', 'LISTENED', 'TRACKS', 'SIZE', 'NOTES']]
	for grouping in groupings {
		rows << [shown_love(grouping.love), shown_grouping(grouping.name), grouping.earliest,
			grouping.latest, grouping.mixes.str(), grouping.listened.str(), grouping.tracks.str(),
			format_size(grouping.size), grouping.notes]
	}
	print_table(rows, [4, 5, 6, 7])
}

// no_grouping is what is shown for the grouping of the mixes that have none.
const no_grouping = 'No grouping'

// shown_grouping is the name of a grouping as it's printed, which is in italics
// (if the terminal can show that) for the mixes that have no grouping.
fn shown_grouping(name string) string {
	if name != '' {
		return name
	}

	return if term.can_show_color_on_stdout() { term.italic(no_grouping) } else { no_grouping }
}
