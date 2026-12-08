module main

import os
import rand
import time
import elliotchance.vsql.vsql

// SetArg is an argument of a command that sets a field of everything that the
// query lists, such as "-set-love=true".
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
			return error('${arg} has to be a field and a value, such as -set-loved=true')
		}
		sets << SetArg{
			// A dash is the same as an underscore, as in -set-track-total.
			field: name.all_after('set-').all_before('=').to_lower().replace('-', '_')
			value: name.all_after('=')
		}
	}

	return rest, sets
}

// mix_set_fields are the fields of a mix that can be set, which have the names
// that they have in a query. loved and db_text_fields only exist in the database,
// listened adds a listen (which is now) to the database, and tracklist is written
// to the cue sheet of the mix. The others are
// from the audio file, so they are written to the tag of the file, and then the
// file is synced to read them back.
//
// urls are its addresses, which only exist in the database (see set_related).
//
// What can't be set is what a mix is rather than what it's called (its ID, path
// and duration). Its cover is an image from a file or an address (see
// cover_image).
const mix_set_fields = ['loved', 'listened', 'name', 'episode', 'location', 'grouping', 'track_number',
	'track_total', 'disc_number', 'disc_total', 'artist', 'album_artist', 'title', 'album', 'date',
	'genre', 'comment', 'composer', 'cover', 'tracklist', 'urls']

// db_text_fields are the fields of a mix that are text that only exists in the
// database.
const db_text_fields = ['name', 'episode', 'location']

// parse_set_bool is the value of a field that is true or false.
fn parse_set_bool(set SetArg) !bool {
	return match set.value.to_lower() {
		'true', 'yes', '1' { true }
		'false', 'no', '0' { false }
		else { error('"${set.value}" is not a value for ${set.field}, it is true or false') }
	}
}

// set_mixes sets fields of the mixes that have the IDs. Nothing is changed if
// any of the fields can't be set.
//
// A field of the audio files is written to the files first, and then they are
// synced, so the database only ever has what the files have. If a file can't be
// written, the ones before it have been.
// SetOptions is how fields are set. With organize, the file of each mix is
// moved to where the settings say (see organize.v) after it is set. progress
// is told how many of the mixes are done after each one, as each has its file
// written (see Progress).
@[params]
struct SetOptions {
	organize bool
	progress fn (done int, total int) = unsafe { nil }
}

fn set_mixes(db_path string, ids []string, sets []SetArg, options SetOptions) ! {
	mut loved := ?bool(none)
	// The fields of db_text_fields that are set.
	mut texts := map[string]string{}
	mut tracklist := ?[]TrackLine(none)
	mut listened := false
	mut urls := ?[]string(none)
	// The fields of the audio files. The last of the same field is the one
	// that is set.
	mut tags := map[string]string{}
	// The image of a cover that is set, as a file.
	mut cover_file := ''
	defer {
		if cover_file != '' {
			os.rm(cover_file) or {}
		}
	}
	for set in sets {
		if set.field == 'loved' {
			loved = parse_set_bool(set)!
		} else if set.field in db_text_fields {
			texts[set.field] = set.value.trim_space()
		} else if set.field == 'tracklist' {
			tracklist = parse_tracklist(set.value) or { return error('tracklist ${err.msg()}') }
		} else if set.field == 'urls' {
			urls = set_lines(set.value, false)
		} else if set.field == 'listened' {
			// A listen is something that happened, which is only ever added.
			if !parse_set_bool(set)! {
				return error('a listen can not be removed, -set-listened=true adds one')
			}
			listened = true
		} else if set.field == 'cover' {
			// It's read once for all of them, before anything is set.
			tags['cover'] = ''
			if set.value.trim_space() != '' {
				image := cover_image(set.value.trim_space())!
				os.rm(cover_file) or {}
				cover_file = os.join_path(os.temp_dir(), 'turnip-set-cover-${rand.hex(16)}')
				os.write_file(cover_file, image.bytestr())!
				tags['cover'] = cover_file
			}
		} else if set.field in id3_fields {
			if set.field == 'date' && set.value != '' {
				check_date(set.value)!
			}
			tags[set.field] = set.value
		} else if mixes_kind.fields.any(it.name == mixes_kind.column(set.field)) {
			return error('${set.field} of a mix can not be set, only: ${mix_set_fields.join(', ')}')
		} else {
			return error('unknown field "${set.field}", the fields that can be set are: ${mix_set_fields.join(', ')}')
		}
	}
	// Nothing is set if the files can't be moved.
	organizer := if options.organize { ?Organizer(new_organizer(db_path)!) } else { none }
	if ids.len == 0 {
		return
	}

	// The file of each mix, in their order.
	mut mixes := []MixFile{}
	// What the tracks had in cue sheets before a tracklist is set (see
	// rewrite_changed).
	mut before_cues := map[string]string{}
	{
		mut db := open_db(db_path)!
		defer {
			db.close()
		}
		mut find := db.prepare('SELECT path, cue_path, artist, title, "DATE", genre, duration FROM mixes_data WHERE id = ?')!
		for id in ids {
			mut mix := MixFile{}
			for row in find.query({
				'?1': vsql.new_varchar_value(id)
			})! {
				// The tags that are set are what its cue sheet has.
				mix = MixFile{
					path:     row.get_string('PATH')!
					cue_path: row.get_string('CUE_PATH')!
					artist:   tags['artist'] or { row.get_string('ARTIST')! }
					title:    tags['title'] or { row.get_string('TITLE')! }
					date:     tags['date'] or { row.get_string('DATE')! }
					genre:    tags['genre'] or { row.get_string('GENRE')! }
					duration: row.get_f64('DURATION')!
					// The addresses that it's set to, or the ones it has.
					urls:     urls or { read_urls(mut db, 'mix_urls', id)! }
				}
			}
			if mix.path == '' {
				return error('there is no mix ${id}')
			}
			mixes << mix
		}
		// A track of a tracklist that is set keeps its addresses in the cue
		// sheet.
		// So does a label, where the line has none (as reading the cue sheet
		// back would ignore it).
		if mut lines := tracklist {
			ids_of := track_ids(mut db)!
			rules := label_rules(mut db)!
			for mut line in lines {
				// A label that is a comment is in the comment.
				line.label, line.comment, _ = rules.split(line.label, line.comment)
				if track_id := ids_of[track_key(line.artist, line.title, line.version)] {
					line.urls = read_urls(mut db, 'track_urls', track_id)!
					if split_labels(line.label).len == 0 {
						line.label = read_track_labels(mut db, track_id)!.join(label_separator)
					}
				}
			}
			tracklist = lines
			before_cues = cue_state(mut db)!
		}
	}
	paths := mixes.map(it.path)

	file_sets := id3_fields.filter(it in tags).map(SetArg{it, tags[it]})
	now := time.utc().format_ss_micro()
	rewrites_cue := tracklist == none && (urls != none || cue_tags.any(it in tags))
	mut done := 0
	mut problem := ''
	mut not_moved := ''
	for mix in mixes {
		path := mix.path
		set_mix(db_path, mix, file_sets, loved, texts, if listened { now } else { '' }, tracklist) or {
			problem = err.msg()
			break
		}
		done++
		// A cue sheet has the addresses of its mix and some of its tags (see
		// cue_with_tracks), which it's written with before it's moved. (A
		// tracklist that was set was written with them.)
		if rewrites_cue && mix.cue_path != '' {
			mut change := CueChange{}
			change.mix_urls[path] = mix.urls
			write_cues(db_path, [path], change) or {
				problem = err.msg()
				break
			}
		}
		if o := organizer {
			o.organize_mix(db_path, path) or {
				not_moved = err.msg()
				break
			}
		}
		if options.progress != unsafe { nil } {
			options.progress(done, mixes.len)
		}
	}

	// A track of a tracklist that was set can have other labels or addresses
	// now, which the cue sheets of its other mixes have too.
	if _ := tracklist {
		if done > 0 {
			rewrite_changed(db_path, before_cues, mixes[..done].map(it.path))!
		}
	}

	// What is calculated from the mixes is calculated once, for the ones that
	// were changed, and so are their addresses.
	if done > 0 {
		mut db := open_db(db_path)!
		defer {
			db.close()
		}
		if _ := urls {
			db.query('START TRANSACTION')!
			set_related(mut db, mixes_kind, ids[..done], urls, none) or {
				db.query('ROLLBACK')!
				return err
			}
			db.query('COMMIT')!
		}
		finish_sync(mut db)!
	}
	if not_moved != '' {
		after := paths.len - done
		return error('${paths[done - 1]}: ${not_moved}\nIt was changed, but it was not moved. ${done - 1} before it ${if done - 1 == 1 {
			'was'
		} else {
			'were'
		}} changed and moved, and ${after} after it ${if after == 1 {
			'was'
		} else {
			'were'
		}} not changed.')
	}
	if problem != '' {
		after := paths.len - done - 1
		return error('${paths[done]}: ${problem}\nIt was not changed, in the file or in the database. ${done} before it ${if done == 1 {
			'was'
		} else {
			'were'
		}} changed and ${after} after it ${if after == 1 {
			'was'
		} else {
			'were'
		}} not.')
	}
}

// same_cue is if two cue sheets are the same, but for when they were written.
fn same_cue(a string, b string) bool {
	lines := fn (text string) []string {
		return text.split_into_lines().map(it.trim_right(' \t')).filter(!it.to_upper().starts_with('REM GENERATED ON '))
	}

	return lines(a) == lines(b)
}

// set_mix sets what is given of the mix of a file: the tags of the file, if
// it's loved and a listen at a time (or none without one). It's all of it or
// none of it. The file is written first, and it's not written at all if any of
// its tags can't be. Then the database is changed in one transaction, where the
// file is read back so that the database only ever has what the file has.
// cue_tags are the tags of a mix that its cue sheet has (see cue_with_tracks).
const cue_tags = ['artist', 'title', 'date', 'genre']

// MixFile is the file of a mix, and what set_mix needs to know of it.
struct MixFile {
	path     string
	cue_path string
	artist   string
	title    string
	date     string
	genre    string
	duration f64
	// urls are the addresses of the mix, which a cue sheet that is written
	// has (see cue_with_tracks).
	urls []string
}

fn set_mix(db_path string, mix MixFile, file_sets []SetArg, loved ?bool, texts map[string]string, listened_time string, tracklist ?[]TrackLine) ! {
	path := mix.path
	// The tracklist is written to its cue sheet, which is a new one next to
	// the file (with the same name) if it has none. It's made before anything
	// is written, as a cue sheet of several files can't be changed.
	mut cue := ''
	mut cue_text := ''
	if lines := tracklist {
		cue = if mix.cue_path != '' { mix.cue_path } else { path.all_before_last('.') + '.cue' }
		existing := if os.exists(cue) { os.read_file(cue)! } else { '' }
		if existing == '' && lines.len == 0 {
			cue = ''
		} else {
			cue_text = cue_with_tracks(existing, os.file_name(path), CueMix{
				artist: mix.artist
				title:  mix.title
				date:   mix.date
				genre:  mix.genre
				urls:   mix.urls
			}, mix.duration, lines, time.utc().format_rfc3339()) or {
				return error('${cue}: ${err.msg()}')
			}
			// A cue sheet that would be the same isn't written (or read).
			if same_cue(existing, cue_text) {
				cue = ''
			}
		}
	}
	mut loved_now := map[string]bool{}
	if new_loved := loved {
		loved_now[path] = new_loved
	}
	mut texts_now := map[string]map[string]string{}
	if texts.len > 0 {
		texts_now[path] = texts.clone()
	}
	mut listened := map[string]string{}
	if listened_time != '' {
		listened[path] = listened_time
	}

	if file_sets.len > 0 || cue != '' {
		if file_sets.len > 0 {
			write_tag_fields(path, file_sets)!
		}
		if cue != '' {
			os.write_file(cue, cue_text)!
		}
		// The sync keeps what only the database has, such as the ID, and reads
		// the cue sheet back.
		stats := sync_with(db_path, [path], SyncOptions{
			force:      true
			loved:      loved_now
			texts:      texts_now
			listened:   listened
			cues:       if cue == '' { []string{} } else { [cue] }
			unfinished: true
			quiet:      true
		})!
		if stats.failed > 0 || stats.added + stats.updated == 0 {
			return error('the file was written, but it could not be read back, so the database has it as it was')
		}
		return
	}

	// Nothing of the file, so only the database.
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	db.query('START TRANSACTION')!
	set_mix_row(mut db, path, loved, texts, listened_time) or {
		db.query('ROLLBACK')!
		return err
	}
	db.query('COMMIT')!
}

// set_mix_row is what set_mix does to the database without a file to read.
fn set_mix_row(mut db vsql.Connection, path string, loved ?bool, texts map[string]string, listened_time string) ! {
	if new_loved := loved {
		mut update := db.prepare('UPDATE mixes_data SET loved = ?, ${modified} WHERE path = ?')!
		update.query({
			'?1': vsql.new_boolean_value(new_loved)
			'?2': vsql.new_varchar_value(path)
		})!
	}
	for field, value in texts {
		mut update := db.prepare('UPDATE mixes_data SET ${field} = ?, ${modified} WHERE path = ?')!
		update.query({
			'?1': vsql.new_varchar_value(value)
			'?2': vsql.new_varchar_value(path)
		})!
	}
	if listened_time != '' {
		mut listen := db.prepare('INSERT INTO listened (path, listened_time) VALUES (?, ?)')!
		listen.query({
			'?1': vsql.new_varchar_value(path)
			'?2': listened_value(listened_time)!
		})!
	}
}

// name_fields are the fields of the mixes that have the names of a kind, which
// is where its name is from. An artist is the artist or the album artist of a
// mix.
const name_fields = {
	'groupings': ['grouping']
	'genres':    ['genre']
	'artists':   ['artist', 'album_artist']
}

// writes_files is if setting fields of a kind can write the files of mixes:
// those of the mixes, and the names that are from them (such as a grouping).
// Only then can the files be moved after (see SetOptions).
fn (k Kind) writes_files() bool {
	return k.name == 'mixes' || k.name in name_fields
}

// set_fields are the fields of a kind that can be set. For the mixes they are
// the tags of their files and what only the database has of them. What has a
// name (such as a grouping) can be loved, have its notes set and be given
// another name, which is set in the files of its mixes. A track is loved and
// has labels. Each of them but a row of a tracklist has addresses (urls).
fn (k Kind) set_fields() []string {
	if k.name == 'mixes' {
		return mix_set_fields
	}
	if k.name == 'tracks' {
		return ['loved', 'labels', 'urls']
	}
	// A label has a name, but it's of the tracks rather than of the mixes.
	if k.name !in name_fields && k.name != 'labels' {
		return ['loved']
	}

	return if k.fields.any(it.name == k.column('notes')) {
		['loved', 'name', 'notes', 'urls']
	} else {
		['loved', 'name', 'urls']
	}
}

// CueChange is what changes in the cue sheets of mixes (see rewrite_cues): the
// labels of tracks (as their text, such as "Armada / Armind") and the
// addresses of tracks (by their IDs) and of mixes (by their paths). What isn't
// in it is as it is in the database.
struct CueChange {
mut:
	labels     map[string]string
	track_urls map[string][]string
	mix_urls   map[string][]string
}

// track_cue_paths are the mixes that have any of the tracks in their
// tracklists, which are the mixes with a cue sheet, by their paths.
fn track_cue_paths(db_path string, ids []string) ![]string {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	mut paths := []string{}
	mut find := db.prepare('SELECT DISTINCT mix_path FROM tracklists_data WHERE track_id = ?')!
	for id in ids {
		for row in find.query({
			'?1': vsql.new_varchar_value(id)
		})! {
			path := row.get_string('MIX_PATH')!
			if path !in paths {
				paths << path
			}
		}
	}
	paths.sort()

	return paths
}

// rewrite_cues writes the cue sheets of the mixes (by their paths) with a
// change, which are the tracklists that they have with what the cue sheets
// have of their tracks (REM LABEL and the label in the title, see
// cue_with_tracks, and REM URL) and of the mix (REM URL). What isn't in the
// change is what the database has. Each mix is written
// as setting its tracklist does (see set_mix), so its cue sheet is read back,
// which adds what the database didn't have. If a cue sheet can't be written
// (such as one of several files) it stops there, and the ones before it have
// been.
fn rewrite_cues(db_path string, paths []string, change CueChange) ! {
	if paths.len == 0 {
		return
	}
	write_cues(db_path, paths, change)!
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	finish_sync(mut db)!
}

// write_cues is rewrite_cues without what is calculated from the mixes after
// (see finish_sync), which the caller does.
fn write_cues(db_path string, paths []string, change CueChange) ! {
	if paths.len == 0 {
		return
	}
	mut mixes := []MixFile{}
	mut tracklists := [][]TrackLine{}
	{
		mut db := open_db(db_path)!
		defer {
			db.close()
		}
		mut track_names := map[string][]string{}
		for row in db.query('SELECT id, artist, title, version FROM tracks_data')! {
			track_names[row.get_string('ID')!] = [row.get_string('ARTIST')!, row.get_string('TITLE')!,
				row.get_string('VERSION')!]
		}
		mut mix := db.prepare('SELECT id, cue_path, artist, title, "DATE", genre, duration FROM mixes_data WHERE path = ?')!
		mut tracks := db.prepare('SELECT ${tracklist_columns} FROM tracklists_data WHERE mix_path = ? ORDER BY track_number')!
		for path in paths {
			for row in mix.query({
				'?1': vsql.new_varchar_value(path)
			})! {
				mixes << MixFile{
					path:     path
					cue_path: row.get_string('CUE_PATH')!
					artist:   row.get_string('ARTIST')!
					title:    row.get_string('TITLE')!
					date:     row.get_string('DATE')!
					genre:    row.get_string('GENRE')!
					duration: row.get_f64('DURATION')!
					urls:     change.mix_urls[path] or {
						read_urls(mut db, 'mix_urls', row.get_string('ID')!)!
					}
				}
			}
			// (A mix that isn't there has nothing to write.)
			if mixes.len == tracklists.len {
				continue
			}
			mut lines := []TrackLine{}
			for row in tracks.query({
				'?1': vsql.new_varchar_value(path)
			})! {
				id := row.get_string('TRACK_ID')!
				mut line := tracklist_line(row, track_names)!
				line.label = change.labels[id] or {
					read_track_labels(mut db, id)!.join(label_separator)
				}
				line.urls = change.track_urls[id] or { read_urls(mut db, 'track_urls', id)! }
				lines << line
			}
			tracklists << lines
		}
	}

	for i, mix in mixes {
		set_mix(db_path, mix, [], none, map[string]string{}, '', tracklists[i]) or {
			return error('${mix.path}: ${err.msg()}')
		}
	}
}

// rewrite_changed writes the cue sheets of the tracks whose labels or
// addresses are not what they were (before, see cue_state), other than those
// of the mixes that were written (by their paths). Each has what the database
// has now (see rewrite_cues).
fn rewrite_changed(db_path string, before map[string]string, written []string) ! {
	mut changed := []string{}
	{
		mut db := open_db(db_path)!
		defer {
			db.close()
		}
		after := cue_state(mut db)!
		for id, state in after {
			if before[id] or { '' } != state {
				changed << id
			}
		}
		for id, _ in before {
			if id !in after {
				changed << id
			}
		}
	}
	rewrite_cues(db_path, track_cue_paths(db_path, changed)!.filter(it !in written), CueChange{})!
}

// set_lines are the values of a field that is one per line, such as the
// addresses of a mix: without the empty lines and the ones that are there
// before (whatever their case, with ignore_case).
fn set_lines(value string, ignore_case bool) []string {
	mut lines := []string{}
	mut seen := map[string]bool{}
	for line in value.split_into_lines() {
		text := line.trim_space()
		key := if ignore_case { text.to_lower() } else { text }
		if text == '' || key in seen {
			continue
		}
		seen[key] = true
		lines << text
	}

	return lines
}

// set_related sets what is in another table of the things of a kind that have
// the keys (see Kind.key): their addresses (in the table of url_tables of the
// kind) and the labels of tracks (see track_labels_table). Those of a mix and
// of a track are in the cue sheets too (see rewrite_cues). Each of them then has those and no
// others. What it has already stays as it is, such as the notes of an address.
// A label that it no longer has stays a label (see labels_table).
fn set_related(mut db vsql.Connection, kind Kind, keys []string, urls ?[]string, labels ?[]string) ! {
	if new_urls := urls {
		table := '${kind.one}_urls'
		of := quoted_name(url_tables[table])
		// An address of a name is by the name without its case.
		matches := if key := url_key(table) { '${key} = ?' } else { '${of} = ?' }
		for key in keys {
			match_value := vsql.new_varchar_value(if _ := url_key(table) {
				key.trim_space().to_lower()
			} else {
				key
			})
			mut find := db.prepare('SELECT url FROM ${table} WHERE ${matches}')!
			mut existing := []string{}
			for row in find.query({
				'?1': match_value
			})! {
				existing << row.get_string('URL')!
			}
			mut delete := db.prepare('DELETE FROM ${table} WHERE ${matches} AND url = ?')!
			for url in existing.filter(it !in new_urls) {
				delete.query({
					'?1': match_value
					'?2': vsql.new_varchar_value(url)
				})!
			}
			mut insert := db.prepare('INSERT INTO ${table} (${of}, url) VALUES (?, ?)')!
			for url in new_urls.filter(it !in existing) {
				insert.query({
					'?1': vsql.new_varchar_value(key)
					'?2': vsql.new_varchar_value(url)
				})!
			}
		}
	}
	if all_labels := labels {
		// What is ignored or a comment is never a label (see LabelRules).
		rules := label_rules(mut db)!
		new_labels := all_labels.filter(rules.is_label(it))
		wanted := new_labels.map(it.to_lower())
		mut names := table_names(mut db, 'labels')!
		for id in keys {
			mut find := db.prepare('SELECT label FROM track_labels WHERE track_id = ?')!
			mut existing := map[string]bool{}
			for row in find.query({
				'?1': vsql.new_varchar_value(id)
			})! {
				existing[row.get_string('LABEL')!.to_lower()] = true
			}
			mut delete := db.prepare('DELETE FROM track_labels WHERE track_id = ? AND label_key = ?')!
			for label, _ in existing {
				if label !in wanted {
					delete.query({
						'?1': vsql.new_varchar_value(id)
						'?2': vsql.new_varchar_value(label)
					})!
				}
			}
			mut known := map[string]bool{}
			for label in new_labels {
				if label.to_lower() !in existing {
					add_track_label(mut db, mut known, mut names, id, label)!
				}
			}
		}
	}
}

// set_kind sets fields of the things of a kind that have the keys (see
// Kind.key), and returns their keys as they are after it, as a name is one.
// Nothing is changed if any of the fields can't be set.
fn set_kind(db_path string, kind Kind, keys []string, sets []SetArg, options SetOptions) ![]string {
	if kind.name == 'mixes' {
		set_mixes(db_path, keys, sets, options)!
		return keys
	}

	// The last of the same field is the one that is set.
	can_set := kind.set_fields()
	mut loved := ?bool(none)
	mut notes := ?string(none)
	mut name := ?string(none)
	mut urls := ?[]string(none)
	mut labels := ?[]string(none)
	for set in sets {
		if set.field !in can_set {
			return error('${set.field} of the ${kind.name} can not be set, only: ${can_set.join(', ')}')
		}
		match set.field {
			'loved' { loved = parse_set_bool(set)! }
			'notes' { notes = set.value }
			'urls' { urls = set_lines(set.value, false) }
			'labels' { labels = set_lines(set.value, true) }
			else { name = set.value.trim_space() }
		}
	}
	if sets.len == 0 {
		return keys
	}

	// The labels and the addresses of a track are in the cue sheets of its
	// mixes, which are written first.
	if kind.name == 'tracks' && (labels != none || urls != none) {
		mut change := CueChange{}
		for key in keys {
			if new_labels := labels {
				change.labels[key] = new_labels.join(label_separator)
			}
			if new_urls := urls {
				change.track_urls[key] = new_urls
			}
		}
		rewrite_cues(db_path, track_cue_paths(db_path, keys)!, change)!
	}

	mut now := keys.clone()
	if new_name := name {
		for i, key in keys {
			now[i] = rename(db_path, kind, key, new_name, options)!
		}
	}

	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	// All of them, or none of them.
	db.query('START TRANSACTION')!
	set_rows(mut db, kind, now, loved, notes) or {
		db.query('ROLLBACK')!
		return err
	}
	set_related(mut db, kind, now, urls, labels) or {
		db.query('ROLLBACK')!
		return err
	}
	db.query('COMMIT')!

	return now
}

// set_rows sets what only the database has of the rows of a kind that have the
// keys.
fn set_rows(mut db vsql.Connection, kind Kind, keys []string, loved ?bool, notes ?string) ! {
	mut sets := map[string]vsql.Value{}
	if new_loved := loved {
		sets['loved'] = vsql.new_boolean_value(new_loved)
	}
	if new_notes := notes {
		sets['notes'] = vsql.new_varchar_value(new_notes)
	}
	for key in keys {
		where, values := data_row(mut db, kind, key)!
		for column, value in sets {
			mut update := db.prepare('UPDATE ${data_table(kind.name)} SET ${column} = ?, ${modified} WHERE ${where.join(' AND ')}')!
			mut params := {
				'?1': value
			}
			for i, v in values {
				params['?${i + 2}'] = v
			}
			update.query(params)!
		}
	}
}

// data_row is which row of the table of a kind (see data_table) has a key, as
// the conditions of a WHERE (with a ? for each value) and the values. The key
// of a row of the tracklists is made from its mix and its number (see the
// view), which are its key in the table. A key that isn't of a row has no
// conditions that are true.
fn data_row(mut db vsql.Connection, kind Kind, key string) !([]string, []vsql.Value) {
	if kind.name != 'tracklists' {
		return ['${kind.short(kind.key)} = ?'], [vsql.new_varchar_value(key)]
	}

	mut path := ''
	number := key.all_after('-').int()
	if key.starts_with(tracklist_id_prefix) && key.contains('-') {
		mut find := db.prepare('SELECT path FROM mixes_data WHERE id = ?')!
		for row in find.query({
			'?1': vsql.new_varchar_value(mix_id_prefix + key[tracklist_id_prefix.len..].all_before('-'))
		})! {
			path = row.get_string('PATH')!
		}
	}

	return ['mix_path = ?', 'track_number = ?'], [vsql.new_varchar_value(path),
		vsql.new_integer_value(number)]
}

// rename gives another name to something that has one (such as a grouping),
// and returns the name that it has after it.
//
// The name is from the audio files, so it's set in the tag of each of the mixes
// that have it (only that field of them, see set_mixes), which then have the new
// name. An empty name removes it from them.
//
// The row of the name becomes the one of the new name, with what only the
// database has of it (if it's loved, its notes and its addresses). It doesn't
// when the new name has a row already (the mixes are then of that one), when
// there is no new name, for the one without a name, and for an artist or a
// label that tracks have, as those are from the cue sheets. A label is only of
// tracks, so it has no mixes. The row then stays as it is,
// without the mixes.
//
// If a file can't be written it stops there: the mixes before it have the new
// name, that one and the ones after it have the name still, and so does the
// row.
fn rename(db_path string, kind Kind, name string, new_name string, options SetOptions) !string {
	if name == new_name {
		return name
	}

	mut can_rename := false
	// What the tracks of a label have in place of it.
	mut relabel_to := ?string(none)
	// The mixes that have the name, by the field that they have it in.
	mut ids := map[string][]string{}
	{
		mut db := open_db(db_path)!
		defer {
			db.close()
		}

		for field in name_fields[kind.name] {
			for row in db.query('SELECT id, ${quoted_name(field)} FROM mixes_data ORDER BY path')! {
				// A name is without its case, and what has none is the one
				// without a name.
				if text_of(row.get(field.to_upper())!).trim_space().to_lower() == name.to_lower() {
					ids[field] << row.get_string('ID')!
				}
			}
		}

		mut exists := false
		mut other := false
		mut other_name := ''
		mut has_tracks := false
		// The tracks of an artist and of a label are from the cue sheets.
		from_tracks := kind.name in ['artists', 'labels']
		counted := if from_tracks { ', ${kind.column('track_count')}' } else { '' }
		for row in db.query('SELECT ${kind.key}${counted} FROM ${kind.name}')! {
			existing := row.get_string(kind.key.to_upper())!
			if existing == name {
				exists = true
				has_tracks = from_tracks
					&& row.get(kind.column('track_count').to_upper())!.int_value() > 0
			} else if existing.to_lower() == new_name.to_lower() {
				other = true
				other_name = existing
			}
		}
		if !exists {
			return error('there is no ${kind.one} "${name}"')
		}
		// The tracks of a label have the new name in their cue sheets (see
		// relabel_tracks), but those of an artist are not written.
		relabeled := kind.name == 'labels' && has_tracks
		can_rename = name != '' && new_name != '' && !other && (!has_tracks || relabeled)
		if relabeled {
			relabel_to = if other { other_name } else { new_name }
		}
	}
	if to := relabel_to {
		relabel_tracks(db_path, name, to)!
	}

	// The files are written and synced one at a time (see set_mixes), and it
	// stops at one that can't be. A mix that has the name in several fields
	// has them all set at once, so that the sync doesn't find the name in it
	// again.
	mut fields_of := map[string][]string{}
	for field in name_fields[kind.name] {
		for id in ids[field] {
			fields_of[id] << field
		}
	}
	mut with_fields := map[string][]string{}
	for id, fields in fields_of {
		with_fields[fields.join(',')] << id
	}
	for fields, with in with_fields {
		set_mixes(db_path, with, fields.split(',').map(SetArg{it, new_name}), options)!
	}

	// Every file has the new name, so the row can. A sync added a row for the
	// new name, which has nothing that only the database has, so the one that
	// does is in its place.
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	if can_rename {
		db.query('START TRANSACTION')!
		rename_row(mut db, kind, name, new_name) or {
			db.query('ROLLBACK')!
			return err
		}
		db.query('COMMIT')!
	}
	set_derived(mut db)!

	return if can_rename { new_name } else { name }
}

// relabel_tracks gives the tracks that have a label another one (or none, for
// an empty one) in place of it, which is written to their cue sheets (see
// set_kind).
fn relabel_tracks(db_path string, label string, new_label string) ! {
	mut ids := []string{}
	mut labels := []string{}
	{
		mut db := open_db(db_path)!
		defer {
			db.close()
		}
		mut find := db.prepare('SELECT track_id FROM track_labels WHERE label_key = ? ORDER BY track_id')!
		for row in find.query({
			'?1': vsql.new_varchar_value(label.trim_space().to_lower())
		})! {
			id := row.get_string('TRACK_ID')!
			ids << id
			mut now := []string{}
			for existing in read_track_labels(mut db, id)! {
				now << if existing.to_lower() == label.to_lower() { new_label } else { existing }
			}
			labels << set_lines(now.join('\n'), true).join('\n')
		}
	}
	// Tracks that have the same labels after are set together.
	mut same := map[string][]string{}
	for i, id in ids {
		same[labels[i]] << id
	}
	for text, with in same {
		set_kind(db_path, tracks_kind, with, [SetArg{'labels', text}])!
	}
}

// rename_row makes the row of a name the row of a new name, with its
// addresses, in place of a row that the new name has.
fn rename_row(mut db vsql.Connection, kind Kind, name string, new_name string) ! {
	mut added := []string{}
	for row in db.query('SELECT name FROM ${data_table(kind.name)}')! {
		existing := row.get_string('NAME')!
		if existing != name && existing.to_lower() == new_name.to_lower() {
			added << existing
		}
	}
	mut delete := db.prepare('DELETE FROM ${data_table(kind.name)} WHERE name = ?')!
	for existing in added {
		delete.query({
			'?1': vsql.new_varchar_value(existing)
		})!
	}
	mut update := db.prepare('UPDATE ${data_table(kind.name)} SET name = ?, ${modified} WHERE name = ?')!
	update.query({
		'?1': vsql.new_varchar_value(new_name)
		'?2': vsql.new_varchar_value(name)
	})!
	// Its addresses are by its name.
	for table, of in url_tables {
		if table == '${kind.one}_urls' {
			mut move := db.prepare('UPDATE ${table} SET ${quoted_name(of)} = ? WHERE ${quoted_name(of)} = ?')!
			move.query({
				'?1': vsql.new_varchar_value(new_name)
				'?2': vsql.new_varchar_value(name)
			})!
		}
	}
}

// result_keys is the keys (see Kind.key) of the rows of a result, which has to
// have them to set fields of what it lists.
fn result_keys(result QueryResult, key string) ![]string {
	i := result.index(key)
	if i < 0 {
		return error('the query has to select the ${key} of what it lists to set fields of them')
	}

	return result.rows.map(it[i].text)
}
