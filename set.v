module main

import elliotchance.vsql.vsql

// SetArg is an argument of a command that sets a field of everything that
// matches the filter, such as "-set-love=true".
struct SetArg {
	field string
	value string
}

// take_set_args takes the arguments that set a field out of the arguments of a
// command, as they are not flags that the command has to know: the field is in
// the name. They start with one or two dashes.
fn take_set_args(args []string) !([]string, []SetArg) {
	mut rest := []string{}
	mut sets := []SetArg{}
	for arg in args {
		name := arg.trim_left('-')
		if !arg.starts_with('-') || arg.len - name.len > 2 || !name.starts_with('set-') {
			rest << arg
			continue
		}
		if !name.contains('=') || name.all_before('=') == 'set-' {
			return error('${arg} has to be a field and a value, such as -set-love=true')
		}
		sets << SetArg{
			// A dash is the same as an underscore, as in -set-track-total.
			field: name.all_after('set-').all_before('=').to_lower().replace('-', '_')
			value: name.all_after('=')
		}
	}

	return rest, sets
}

// mix_set_fields are the fields of a mix that can be set. love only exists in
// the database. The others are from the audio file, so they are written to the
// tag of the file, and then the file is synced to read them back.
//
// What can't be set is what a mix is rather than what it's called (its ID, path
// and duration), its listens and its tracklist (which are not fields of the
// file) and its cover art.
const mix_set_fields = ['love', 'grouping', 'track', 'track_total', 'disc', 'disc_total', 'artist',
	'title', 'album', 'date', 'genre', 'comment', 'composer']

// parse_set_bool is the value of a field that is true or false.
fn parse_set_bool(set SetArg) !bool {
	return match set.value.to_lower() {
		'true', 'yes', '1' { true }
		'false', 'no', '0' { false }
		else { error('"${set.value}" is not a value for ${set.field}, it is true or false') }
	}
}

// set_mixes sets fields of mixes, and returns the mixes as they are after it.
// Nothing is changed if any of the fields can't be set.
//
// A field of the audio files is written to the files first, and then they are
// synced, so the database only ever has what the files have. If a file can't be
// written, the ones before it have been.
fn set_mixes(db_path string, mixes []Mix, sets []SetArg) ![]Mix {
	mut love := ?bool(none)
	// The fields of the audio files. The last of the same field is the one
	// that is set.
	mut tags := map[string]string{}
	for set in sets {
		if set.field == 'love' {
			love = parse_set_bool(set)!
		} else if set.field in id3_fields {
			if set.field == 'date' && set.value != '' {
				date_period(set.value)!
			}
			tags[set.field] = set.value
		} else if set.field in mix_filter.fields {
			return error('${set.field} of a mix can not be set, only: ${mix_set_fields.join(', ')}')
		} else {
			return error('unknown field "${set.field}", the fields that can be set are: ${mix_set_fields.join(', ')}')
		}
	}
	if mixes.len == 0 {
		return mixes
	}

	if new_love := love {
		mut db := open_db(db_path)!
		mut update := db.prepare('UPDATE files SET love = ? WHERE id = ?')!
		for mix in mixes {
			update.query({
				'?1': vsql.new_boolean_value(new_love)
				'?2': vsql.new_varchar_value(mix.id)
			}) or {
				db.close()
				return err
			}
		}
		db.close()
	}

	if tags.len > 0 {
		file_sets := id3_fields.filter(it in tags).map(SetArg{it, tags[it]})
		for mix in mixes {
			id3_write_fields(mix.path, file_sets)!
		}
		// The sync keeps what only the database has, such as the ID and love.
		stats := sync(db_path, mixes.map(it.path), true)!
		if stats.failed > 0 {
			return error('${stats.failed} of the files could not be synced after they were written')
		}
	}

	// What they are now, in the same order.
	ids := mixes.map(it.id)
	mut changed := find_mixes(db_path, parse_filter([], mix_filter)!)!.filter(it.id in ids)
	changed.sort_with_compare(fn [ids] (a &Mix, b &Mix) int {
		return ids.index(a.id) - ids.index(b.id)
	})

	return changed
}
