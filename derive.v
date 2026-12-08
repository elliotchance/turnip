module main

import elliotchance.vsql.vsql

// Most of what a query of one kind would otherwise need the other tables for,
// such as how many mixes an artist has, is calculated by its view (see
// data_table). What SQL can't calculate is kept in the tables, which
// set_derived does at the end of a sync.

// set_derived sets every column that is calculated from other rows, which is
// the text of the tracklist of each mix, and the cover of each grouping. Only
// the rows that are not right already are written, so that a sync of nothing
// new doesn't write everything again.
fn set_derived(mut db vsql.Connection) ! {
	mut track_names := map[string][]string{}
	for row in db.query('SELECT id, artist, title, version FROM tracks_data')! {
		track_names[row.get_string('ID')!] = [text_of(row.get('ARTIST')!), text_of(row.get('TITLE')!),
			text_of(row.get('VERSION')!)]
	}

	// The tracks of each mix by their numbers.
	mut tracklists := map[string]map[int]TrackLine{}
	for row in db.query('SELECT mix_path, track_number, ${tracklist_columns} FROM tracklists_data')! {
		tracklists[row.get_string('MIX_PATH')!][row.get_int('TRACK_NUMBER')!] = tracklist_line(row,
			track_names)!
	}

	mut texts := map[string]string{}
	for path, numbered in tracklists {
		mut numbers := numbered.keys()
		numbers.sort()
		texts[path] = format_tracklist(numbers.map(numbered[it]))
	}

	set_columns(mut db, 'mixes_data', ['path'], ['tracklist'], fn [texts] (key []vsql.Value) []vsql.Value {
		return [vsql.new_varchar_value(texts[key[0].string_value()])]
	})!
	set_new_paths(mut db)!
	set_grouping_covers(mut db)!
}

// set_new_paths sets the new_path of each mix, which is where turnip organize
// would move it to with the settings (see organized_path), or '' when the root
// directory isn't set. It's the same as its path when it's already there.
fn set_new_paths(mut db vsql.Connection) ! {
	mut root_dir := ''
	mut template := default_file_name
	for row in db.query('SELECT name, setting FROM settings')! {
		match row.get_string('NAME')! {
			root_dir_setting { root_dir = row.get_string('SETTING')! }
			file_name_setting { template = row.get_string('SETTING')! }
			else {}
		}
	}
	mut paths := map[string]string{}
	if root_dir != '' {
		dir := check_root_dir(root_dir) or { '' }
		if dir != '' {
			result := db.query('SELECT * FROM mixes')!
			for row in result {
				mut fields := map[string]string{}
				for column in result.columns {
					name := column.name.sub_entity_name.to_lower()
					value := row.get(name.to_upper())!
					fields[mixes_kind.short(name)] = if value.is_null { '' } else { value.str() }
				}
				paths[fields['path']] = existing_case(organized_path(dir, template, fields))
			}
		}
	}

	set_columns(mut db, 'mixes_data', ['path'], ['new_path'], fn [paths] (key []vsql.Value) []vsql.Value {
		return [vsql.new_varchar_value(paths[key[0].string_value()] or { '' })]
	})!
}

// tracklist_columns are the columns of tracklists_data that tracklist_line
// needs.
const tracklist_columns = 'track_id, start_time, estimated, label, notes'

// tracklist_line is a row of tracklists_data (with tracklist_columns) as a line
// of a tracklist, with the artist, the title and the version of its track (by
// its ID). Where it starts isn't known when it was estimated.
fn tracklist_line(row vsql.Row, track_names map[string][]string) !TrackLine {
	name := track_names[row.get_string('TRACK_ID')!] or { ['', '', ''] }

	return TrackLine{
		start:   if is_loved(row.get('ESTIMATED')!) { -1 } else { row.get_f64('START_TIME')! }
		artist:  name[0]
		title:   name[1]
		version: name[2]
		label:   text_of(row.get('LABEL')!)
		comment: text_of(row.get('NOTES')!)
	}
}

// set_columns sets columns of the rows of a table to what they should be, which
// is from the key of the row. Only the rows that have something else are
// written.
fn set_columns(mut db vsql.Connection, table string, keys []string, columns []string, want fn (key []vsql.Value) []vsql.Value) ! {
	mut changed := [][]vsql.Value{}
	mut values := [][]vsql.Value{}
	for row in db.query('SELECT ${keys.join(', ')}, ${columns.join(', ')} FROM ${table}')! {
		mut key := []vsql.Value{}
		for name in keys {
			key << row.get(name.to_upper())!
		}
		wanted := want(key)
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
	mut where := []string{}
	for name in keys {
		where << '${name} = ?'
	}
	mut update := db.prepare('UPDATE ${table} SET ${sets.join(', ')}, ${modified} WHERE ${where.join(' AND ')}')!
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
