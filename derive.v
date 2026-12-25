module main

import elliotchance.vsql.vsql

// Most of what a query of one kind would otherwise need the other tables for,
// such as how many mixes an artist has, is calculated by its view (see
// data_table). What SQL can't calculate is kept in the tables, which
// set_derived does at the end of a sync.

// set_derived sets every column that is calculated from other rows, which is
// the text of the tracklist of each mix, where organize would move it, and the
// cover of each grouping. Only the rows that are not right already are
// written, so that a sync of nothing new doesn't write everything again.
//
// paths are the mixes (by their files) that were changed, such as by setting
// their fields, which are the only ones that are calculated again. none is
// every mix.
fn set_derived(mut db Db, paths ?[]string) ! {
	if only := paths {
		if only.len == 0 {
			return
		}
	}
	set_tracklist_texts(mut db, paths)!
	set_mix_genres(mut db, paths)!
	set_new_paths(mut db, paths)!
	set_grouping_covers(mut db)!
}

// set_tracklist_texts sets the text of the tracklist of each mix of paths (none
// is every mix), from its rows of tracklists_data.
fn set_tracklist_texts(mut db Db, paths ?[]string) ! {
	mut track_names := map[string][]string{}
	// The tracks of each mix by their numbers.
	mut tracklists := map[string]map[int]TrackLine{}
	if only := paths {
		mut find_lines := db.prepare('SELECT track_number, ${tracklist_columns} FROM tracklists_data WHERE mix_path = ?')!
		mut find_track := db.prepare('SELECT artist, title, version FROM tracks_data WHERE id = ?')!
		for path in only {
			for row in find_lines.query({
				'?1': vsql.new_varchar_value(path)
			})! {
				id := row.get_string('TRACK_ID')!
				if id !in track_names {
					for track in find_track.query({
						'?1': vsql.new_varchar_value(id)
					})! {
						track_names[id] = [text_of(track.get('ARTIST')!), text_of(track.get('TITLE')!),
							text_of(track.get('VERSION')!)]
					}
				}
				tracklists[path][row.get_int('TRACK_NUMBER')!] = tracklist_line(row, track_names)!
			}
		}
	} else {
		for row in db.query('SELECT id, artist, title, version FROM tracks_data')! {
			track_names[row.get_string('ID')!] = [text_of(row.get('ARTIST')!),
				text_of(row.get('TITLE')!), text_of(row.get('VERSION')!)]
		}
		for row in db.query('SELECT mix_path, track_number, ${tracklist_columns} FROM tracklists_data')! {
			tracklists[row.get_string('MIX_PATH')!][row.get_int('TRACK_NUMBER')!] = tracklist_line(row,
				track_names)!
		}
	}

	mut texts := map[string]string{}
	for path, numbered in tracklists {
		mut numbers := numbered.keys()
		numbers.sort()
		texts[path] = format_tracklist(numbers.map(numbered[it]))
	}

	set_columns(mut db, ['tracklist'], paths, fn [texts] (path string) []vsql.Value {
		return [vsql.new_varchar_value(texts[path])]
	})!
}

// set_mix_genres makes the genres of each mix (see mix_genres_table) what its
// genre is split into (see mix_genre_list). Only the rows that are not right
// already are written. The genres of a mix that no longer exists are removed.
// paths are the mixes to do this for, and none is every mix (see set_derived).
fn set_mix_genres(mut db Db, paths ?[]string) ! {
	mut wanted := map[string][]string{}
	mut have := map[string][]string{}
	if only := paths {
		mut find_genre := db.prepare('SELECT genre FROM mixes_data WHERE path = ?')!
		mut find := db.prepare('SELECT genre FROM mix_genres WHERE mix_path = ?')!
		for path in only {
			params := {
				'?1': vsql.new_varchar_value(path)
			}
			for row in find_genre.query(params)! {
				wanted[path] = mix_genre_list(row.get_string('GENRE')!)
			}
			for row in find.query(params)! {
				have[path] << row.get_string('GENRE')!
			}
		}
	} else {
		for row in db.query('SELECT path, genre FROM mixes_data')! {
			wanted[row.get_string('PATH')!] = mix_genre_list(row.get_string('GENRE')!)
		}
		for row in db.query('SELECT mix_path, genre FROM mix_genres')! {
			have[row.get_string('MIX_PATH')!] << row.get_string('GENRE')!
		}
	}

	mut delete := db.prepare('DELETE FROM mix_genres WHERE mix_path = ? AND genre = ?')!
	mut insert := db.prepare('INSERT INTO mix_genres (mix_path, genre) VALUES (?, ?)')!
	for path, genres in have {
		want := wanted[path] or { []string{} }
		for genre in genres {
			if genre !in want {
				delete.query({
					'?1': vsql.new_varchar_value(path)
					'?2': vsql.new_varchar_value(genre)
				})!
			}
		}
	}
	for path, want in wanted {
		has := have[path] or { []string{} }
		for genre in want {
			if genre !in has {
				insert.query({
					'?1': vsql.new_varchar_value(path)
					'?2': vsql.new_varchar_value(genre)
				})!
			}
		}
	}
}

// mix_genre_list is the genres of a mix from its genre (see split_genres). A
// mix without one has the genre with an empty name.
fn mix_genre_list(genre string) []string {
	genres := split_genres(genre)
	return if genres.len == 0 { [''] } else { genres }
}

// mix_ids_of_paths is the IDs of the mixes of files, by their paths (a path
// that isn't of a mix isn't in it). A path is found as a parameter, never in
// the text of the SQL: vsql changes the text of SQL to its composed Unicode
// (NFC), and macOS has the names of files decomposed (NFD), so a path with an
// accent (such as "Rafaël") would never be equal to it.
fn mix_ids_of_paths(mut db Db, paths []string) !map[string]string {
	mut ids := map[string]string{}
	mut find := db.prepare('SELECT id FROM mixes_data WHERE path = ?')!
	for path in paths {
		for row in find.query({
			'?1': vsql.new_varchar_value(path)
		})! {
			ids[path] = row.get_string('ID')!
		}
	}

	return ids
}

// set_new_paths sets the new_path of each mix, which is where turnip organize
// would move it to with the settings (see organized_path), or '' when the root
// directory isn't set. It's the same as its path when it's already there. paths
// are the mixes to set it of (see set_derived).
fn set_new_paths(mut db Db, paths ?[]string) ! {
	if only := paths {
		if only.len == 0 {
			return
		}
	}
	mut root_dir := ''
	mut template := default_file_name
	for row in db.query('SELECT name, setting FROM settings')! {
		match row.get_string('NAME')! {
			root_dir_setting { root_dir = row.get_string('SETTING')! }
			file_name_setting { template = row.get_string('SETTING')! }
			else {}
		}
	}
	mut new_paths := map[string]string{}
	if root_dir != '' {
		dir := check_root_dir(root_dir) or { '' }
		if dir != '' {
			// Only the fields that the template has are calculated (see
			// template_columns). The mixes that aren't wanted are filtered out
			// here as well, as there can be more than an IN can have.
			mut wanted := map[string]bool{}
			base := 'SELECT ${template_columns(template).join(', ')} FROM mixes'
			mut queries := [base]
			mut some := false
			if only := paths {
				some = true
				for path in only {
					wanted[path] = true
				}
				// They are found by their IDs, as a path can't be in the text
				// of the SQL (see mix_ids_of_paths). An ID that is equal to
				// is found by its index, but any other condition (an IN, or
				// OR) reads all of the mixes, which is slow with their pages
				// (see mix_page_cache). So few of them are one query each.
				if only.len <= max_in_list {
					ids := mix_ids_of_paths(mut db, only)!.values()
					queries = if ids.len <= max_equal_queries {
						ids.map('${base} WHERE ${equals('mix_id', it)}')
					} else {
						['${base} WHERE mix_id IN (${ids.map(sql_text).join(', ')})']
					}
				}
			}
			for query in queries {
				result := db.query(query)!
				for row in result {
					mut fields := map[string]string{}
					for column in result.columns {
						name := column.name.sub_entity_name.to_lower()
						value := row.get(name.to_upper())!
						fields[mixes_kind.short(name)] = if value.is_null { '' } else { value.str() }
					}
					if some && fields['file_path'] !in wanted {
						continue
					}
					new_paths[fields['file_path']] = existing_case(organized_path(dir, template, fields))
				}
			}
		}
	}

	set_columns(mut db, ['new_path'], paths, fn [new_paths] (path string) []vsql.Value {
		return [vsql.new_varchar_value(new_paths[path] or { '' })]
	})!
}

// tracklist_columns are the columns of tracklists_data that tracklist_line
// needs.
const tracklist_columns = 'track_id, start_time, estimated, label, notes'

// tracklist_line is a row of tracklists_data (with tracklist_columns) as a line
// of a tracklist, with the artist, the title and the version of its track (by
// its ID).
fn tracklist_line(row vsql.Row, track_names map[string][]string) !TrackLine {
	name := track_names[row.get_string('TRACK_ID')!] or { ['', '', ''] }

	return TrackLine{
		start:     row.get_f64('START_TIME')!
		estimated: is_loved(row.get('ESTIMATED')!)
		artist:    name[0]
		title:     name[1]
		version:   name[2]
		label:     text_of(row.get('LABEL')!)
		comment:   text_of(row.get('NOTES')!)
	}
}

// max_in_list is the most values that a query has in an IN list, rather than
// filtering out the rows that aren't wanted itself.
const max_in_list = 100

// max_equal_queries is the most paths that are found with a query each (see
// set_new_paths), which is faster than one query with all of them.
const max_equal_queries = 40

// set_columns sets columns of the mixes (in mixes_data) to what they should be,
// which is from the path of the mix. Only the rows that have something else are
// written. paths are the mixes to set them of, none is every mix.
fn set_columns(mut db Db, columns []string, paths ?[]string, want fn (path string) []vsql.Value) ! {
	query := 'SELECT path, ${columns.join(', ')} FROM mixes_data'
	mut rows := []vsql.Row{}
	if only := paths {
		mut find := db.prepare('${query} WHERE path = ?')!
		for path in only {
			for row in find.query({
				'?1': vsql.new_varchar_value(path)
			})! {
				rows << row
			}
		}
	} else {
		for row in db.query(query)! {
			rows << row
		}
	}
	mut changed := [][]vsql.Value{}
	mut values := [][]vsql.Value{}
	for row in rows {
		key := [row.get('PATH')!]
		wanted := want(key[0].string_value())
		mut same := true
		for i, name in columns {
			if !same_value(row.get(name.to_upper())!, wanted[i]) {
				same = false
			}
		}
		if !same {
			changed << key
			values << wanted
		}
	}
	if changed.len == 0 {
		return
	}

	mut sets := []string{}
	for name in columns {
		sets << '${name} = ?'
	}
	mut update := db.prepare('UPDATE mixes_data SET ${sets.join(', ')}, ${modified} WHERE path = ?')!
	for n, key in changed {
		mut params := map[string]vsql.Value{}
		for i, value in values[n] {
			params['?${i + 1}'] = value
		}
		for i, value in key {
			params['?${columns.len + i + 1}'] = value
		}
		update.query(params)!
	}
}

// same_value is if two values of a column are the same.
fn same_value(a vsql.Value, b vsql.Value) bool {
	if a.is_null || b.is_null {
		return a.is_null && b.is_null
	}

	return a.str() == b.str()
}

// text_of is the text of a value, which is empty for NULL.
fn text_of(value vsql.Value) string {
	return if value.is_null { '' } else { value.str() }
}
