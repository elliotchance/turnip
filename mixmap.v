module main

// A mix is what it was imported as (its fields that start with mix_, such as
// mix_title), and its file has tags of its own (file_title). The two are only
// connected by the settings of the tags (see mapped_tag_sets), which say what each
// tag is written as from the fields of the mix, if it is written at all. They are
// the same settings that an import writes the tags by, as what a mix has is
// named as what is imported is (mix_artist is import_artist).

// mix_import_fields are the fields of a mix that an import sets, which are
// only in the database, so setting them never writes a file.
const mix_import_fields = ['title', 'full_title', 'artist', 'date', 'source', 'genre', 'duration', 'episode',
	'location']

// mix_variables are the variables of what is imported (see
// tracklist_variables) with what a mix has, by the ID of the mix.
fn mix_variables(db_path string, id string) !map[string]string {
	mut columns := mix_import_fields.map(mixes_kind.column(it))
	columns << 'mix_urls'
	result := run_query(db_path, 'SELECT ${columns.join(', ')} FROM mixes WHERE ${equals('mix_id', id)}')!
	if result.rows.len == 0 {
		return error('there is no mix ${id}')
	}
	// What a mix doesn't have is empty, so that a variable of it isn't left as it is.
	mut values := map[string]string{}
	for variable in tracklist_variables {
		values[variable.name] = ''
	}
	for i, column in result.columns {
		field := mixes_kind.short(column)
		text := result.rows[0][i].text
		if field == 'urls' {
			// The short link is the address of the site that it was imported
			// from.
			values['import_short_url'] = text.split_into_lines().filter(it.contains('1001.tl/'))#[..1].join('')
			continue
		}
		values['import_${field}'] = if field == 'duration' {
			// The site shows it as H:MM:SS.
			if text.f64() > 0 { format_hms(text.f64()) } else { '' }
		} else {
			text
		}
	}
	values['import_year'] = values['import_date']#[..4]

	return values
}

// mapped_tag_sets are the tags of the file of a mix (the fields that start with
// file_) as the settings set them from what the mix has, which is only the ones
// that are enabled. A tag whose value is only from what the mix doesn't have
// isn't set.
fn mapped_tag_sets(db_path string, id string) ![]SetArg {
	settings := find_settings(db_path)!
	fields := tracklist_fields(settings).filter(it.field.starts_with(file_prefix))

	mut values := mix_variables(db_path, id)!
	add_mix_fields(db_path, id, fields, mut values)!

	return tracklist_sets(fields, values, db_path)!
}

// write_tags writes the tags of the files of mixes (by their IDs) from the
// fields of the mix, by the settings of the tags. It returns what was written.
fn write_tags(db_path string, ids []string, progress fn (done int, total int)) ![]string {
	mut written := []string{}
	for i, id in ids {
		sets := mapped_tag_sets(db_path, id)!
		if sets.len > 0 {
			set_mixes(db_path, [id], sets)!
		}
		written << '${id}: ${sets.map(setting_arg(it.field, it.value)).join(' ')}'
		progress(i + 1, ids.len)
	}

	return written
}

// refill_mixes sets the fields of the mixes (by their IDs) that are only in the
// database from the page of their tracklist that they have kept, by the
// settings, without writing any file. With dry_run nothing is set, and what
// the page would set (all of it, such as the tags of the file) is printed. Those that have no page are left as they
// are. It returns how many were set.
fn refill_mixes(db_path string, ids []string, dry_run bool, progress fn (done int, total int)) !int {
	mut set := 0
	for i, id in ids {
		sets := tracklist_page_sets(db_path, id) or {
			progress(i + 1, ids.len)
			continue
		}
		if dry_run {
			// Everything that the page would set, as the arguments of turnip mixes.
			println('${id}: ${sets.map(setting_arg(it.field, it.value)).join(' ')}')
			set++
			progress(i + 1, ids.len)
			continue
		}
		only := sets.filter(it.field in mix_import_fields)
		if only.len > 0 {
			set_mixes(db_path, [id], only)!
			set++
		}
		progress(i + 1, ids.len)
	}

	return set
}
