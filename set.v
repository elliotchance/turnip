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
// listened adds or removes a listen (see ListenChange), and tracklist is written
// to the cue sheet of the mix. The others are
// from the audio file, so they are written to the tag of the file, and then the
// file is synced to read them back.
//
// urls are its addresses, which only exist in the database (see set_related).
//
// What can't be set is what a mix is rather than what it's called (its ID, path
// and duration). Its cover is an image from a file or an address (see
// cover_image).
const mix_set_fields = ['loved', 'listened', 'title', 'full_title', 'artist', 'date', 'source',
	'genre', 'duration', 'episode', 'location', 'file_grouping', 'file_track_number', 'file_track_total',
	'file_disc_number', 'file_disc_total', 'file_artist', 'file_album_artist', 'file_title',
	'file_album', 'file_date', 'file_genre', 'file_comment', 'file_composer', 'file_cover', 'tracklist',
	'urls']

// db_text_fields are the fields of a mix that are text that only exists in the
// database.
//
// They are the fields of the mix itself (see mix_columns), which is from where it
// was imported, whatever the tags of its file are.
const db_text_fields = ['title', 'full_title', 'artist', 'date', 'source', 'genre', 'duration',
	'episode', 'location']

// mix_columns are the columns of mixes_data that the fields of db_text_fields
// are in.
const mix_columns = {
	'title':      'name'
	'full_title': 'mix_full_title'
	'artist':     'mix_artist'
	'date':       'mix_date'
	'source':     'mix_source'
	'genre':      'mix_genre'
	'duration':   'mix_duration'
	'episode':    'episode'
	'location':   'location'
}

// parse_set_bool is the value of a field that is true or false.
fn parse_set_bool(set SetArg) !bool {
	return match set.value.to_lower() {
		'true', 'yes', '1' { true }
		'false', 'no', '0' { false }
		else { error('"${set.value}" is not a value for ${set.field}, it is true or false') }
	}
}

// ListenAction is what is done to the listens of a mix.
enum ListenAction {
	add
	// undo removes only the last one, by when it was.
	undo
	clear
}

// ListenChange is a change of the listens of a mix. time is when an added one
// was, in UTC (see listened_value).
struct ListenChange {
	action ListenAction
	time   string
}

// listen_counts is how many listens each mix that has any has, by its ID.
fn listen_counts(db_path string) !map[string]int {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	mut of_path := map[string]int{}
	for row in db.query('SELECT path FROM listened')! {
		of_path[row.get_string('PATH')!]++
	}
	mut counts := map[string]int{}
	mut find := db.prepare('SELECT id FROM mixes_data WHERE path = ?')!
	for path, count in of_path {
		for row in find.query({
			'?1': vsql.new_varchar_value(path)
		})! {
			counts[row.get_string('ID')!] = count
		}
	}

	return counts
}

// parse_listen is the value of listened: true is a listen now, a date is one on
// that day, undo removes the last one and false removes all of them.
fn parse_listen(value string) !ListenChange {
	now := time.utc().format_ss_micro()
	text := value.trim_space().to_lower()
	match text {
		'true', 'yes', '1' {
			return ListenChange{.add, now}
		}
		'false', 'no', '0' {
			return ListenChange{.clear, ''}
		}
		'undo' {
			return ListenChange{.undo, ''}
		}
		else {}
	}

	problem := '"${value}" is not a value for listened, it is true, a date (YYYY-MM-DD), undo or false'
	check_date(text) or { return error(problem) }
	noon := time.parse('${text} 12:00:00') or { return error(problem) }
	if text.len != 10 || noon.format_ss()[..10] != text {
		return error(problem)
	}
	today := time.now().format_ss()[..10]
	if text > today {
		return error('${text} is in the future, so it can not have been listened to then')
	}
	if text == today {
		return ListenChange{.add, now}
	}

	// Only the day is known, so it's in the middle of it, where a change of
	// daylight saving stays on the same day. The seconds are the ones now, as a
	// mix can't have two listens at the same time.
	return ListenChange{.add, noon.local_to_utc().format_ss()[..16] + now[16..]}
}

// apply changes the listens of the mix at a path, which is in the transaction
// of what else is set. Removing one from a mix without any changes nothing.
fn (c ListenChange) apply(mut db Db, path string) ! {
	if c.action == .add {
		mut add := db.prepare('INSERT INTO listened (path, listened_time) VALUES (?, ?)')!
		add.query({
			'?1': vsql.new_varchar_value(path)
			'?2': listened_value(c.time)!
		})!
		return
	}
	if c.action == .clear {
		mut clear := db.prepare('DELETE FROM listened WHERE path = ?')!
		clear.query({
			'?1': vsql.new_varchar_value(path)
		})!
		return
	}
	mut find := db.prepare('SELECT MAX(listened_time) AS last_time FROM listened WHERE path = ?')!
	mut undo := db.prepare('DELETE FROM listened WHERE path = ? AND listened_time = ?')!
	mut found := find.query({
		'?1': vsql.new_varchar_value(path)
	})!
	column := found.columns[0]
	for row in found {
		last := row.get_column(column)!
		if !last.is_null {
			undo.query({
				'?1': vsql.new_varchar_value(path)
				'?2': last
			})!
		}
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
	mut listened := ?ListenChange(none)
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
		// A field of the file is file_ in a query (such as file_title), and what the
		// tag of the file calls it without that.
		tag := if set.field.starts_with(file_prefix) { set.field[file_prefix.len..] } else { '' }
		if set.field == 'loved' {
			loved = parse_set_bool(set)!
		} else if set.field in db_text_fields {
			value := set.value.trim_space()
			if set.field == 'date' && value != '' {
				check_date(value)!
			}
			// A duration is in seconds in the database, and is written as the
			// site shows it (such as 1:59:47) or as a number.
			texts[mix_columns[set.field]] = if set.field == 'duration' {
				parse_duration_seconds(value)!.str()
			} else {
				value
			}
		} else if set.field == 'tracklist' {
			tracklist = parse_tracklist(set.value) or { return error('tracklist ${err.msg()}') }
		} else if set.field == 'urls' {
			urls = set_lines(set.value, false)
		} else if set.field == 'listened' {
			listened = parse_listen(set.value)!
		} else if tag == 'cover' {
			// It's read once for all of them, before anything is set.
			tags['cover'] = ''
			if set.value.trim_space() != '' {
				image := cover_image(set.value.trim_space())!
				os.rm(cover_file) or {}
				cover_file = os.join_path(os.temp_dir(), 'turnip-set-cover-${rand.hex(16)}')
				os.write_file(cover_file, image.bytestr())!
				tags['cover'] = cover_file
			}
		} else if tag != '' && tag in id3_fields {
			if tag == 'date' && set.value != '' {
				check_date(set.value)!
			}
			// The genres are one per line or between commas, and are written
			// to the tag as values of their own (see split_genres).
			tags[tag] = if tag == 'genre' {
				join_genres([set.value])
			} else {
				set.value
			}
		} else if mixes_kind.has_field(set.field) {
			return error('${set.field} of a mix can not be set, only: ${mix_set_fields.join(', ')}')
		} else {
			return error('unknown field "${set.field}", the fields that can be set are: ${mix_set_fields.join(', ')}')
		}
	}
	// Nothing is set if the files can't be moved.
	organizer := if options.organize { ?Organizer(new_organizer(db_path)!) } else { none }
	mut genre_mode := default_genre_tags
	if 'genre' in tags {
		mut db := open_db(db_path)!
		genre_mode = genre_tags(mut db) or {
			db.close()
			return err
		}
		db.close()
	}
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

	// How the genres are written to the files (see genre_tags_options). The
	// database has all of them, which is what the sync after keeps when a file
	// doesn't.
	mut file_sets := []SetArg{}
	for field in id3_fields.filter(it in tags) {
		if field != 'genre' {
			file_sets << SetArg{field, tags[field]}
			continue
		}
		if is_db_genre(genre_mode) {
			texts['genre'] = tags['genre']
		}
		if genre_mode == 'none' {
			continue
		}
		if value := genre_file_value(genre_mode, tags['genre']) {
			file_sets << SetArg{'genre_text', value}
		} else {
			file_sets << SetArg{'genre', tags['genre']}
		}
	}
	rewrites_cue := tracklist == none && (urls != none || cue_tags.any(it in tags))
	mut done := 0
	mut problem := ''
	mut not_moved := ''
	for mix in mixes {
		path := mix.path
		set_mix(db_path, mix, file_sets, loved, texts, listened, tracklist) or {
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
		// Where they are now, as organizing them moves them, and where they
		// were (whose folders may need another cover file).
		mut changed := paths[..done].clone()
		mut find_path := db.prepare('SELECT path FROM mixes_data WHERE id = ?')!
		for id in ids[..done] {
			for row in find_path.query({
				'?1': vsql.new_varchar_value(id)
			})! {
				path := row.get_string('PATH')!
				if path !in changed {
					changed << path
				}
			}
		}
		finish_sync(mut db, changed)!
		// A mix that was saved is no longer one to come back to, but a comment
		// can be the note that says why it is. The skips table is the user's
		// own (not part of the app), so it may not exist.
		if sets.any(it.field !in ['loved', 'listened', 'file_comment']) {
			clear_skips(mut db, ids[..done])
		}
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
// it's loved and a change of its listens. It's all of it or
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

fn set_mix(db_path string, mix MixFile, file_sets []SetArg, loved ?bool, texts map[string]string, listened ?ListenChange, tracklist ?[]TrackLine) ! {
	path := mix.path
	// The tracklist is written to its cue sheet, which is a new one next to
	// the file (with the same name) if it has none. It's made before anything
	// is written, as a cue sheet of several files can't be changed.
	mut cue := ''
	mut cue_text := ''
	mut edited := EditedTracks{}
	if lines := tracklist {
		mut carried := lines.clone()
		edited = edited_tracks(db_path, path, mut carried)!
		cue, cue_text = mix_cue(mix, carried)!
	}
	mut loved_now := map[string]bool{}
	if new_loved := loved {
		loved_now[path] = new_loved
	}
	mut texts_now := map[string]map[string]string{}
	if texts.len > 0 {
		texts_now[path] = texts.clone()
	}
	mut listened_now := map[string]ListenChange{}
	if change := listened {
		listened_now[path] = change
	}

	if file_sets.len > 0 || cue != '' {
		if file_sets.len > 0 {
			write_tag_fields(path, file_sets)!
		}
		if cue != '' {
			write_logged_file('cue', cue, cue_text)!
			edited.rename(db_path)!
		}
		// The sync keeps what only the database has, such as the ID, and reads
		// the cue sheet back.
		stats := sync_with(db_path, [path], SyncOptions{
			force:      true
			loved:      loved_now
			texts:      texts_now
			listened:   listened_now
			cues:       if cue == '' { []string{} } else { [cue] }
			unfinished: true
			quiet:      true
		})!
		if stats.failed > 0 || stats.added + stats.updated == 0 {
			return error('the file was written, but it could not be read back, so the database has it as it was')
		}
		edited.love(db_path)!
		return
	}

	// Nothing of the file, so only the database.
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	db.query('START TRANSACTION')!
	set_mix_row(mut db, path, loved, texts, listened) or {
		db.query('ROLLBACK')!
		return err
	}
	db.query('COMMIT')!
}

// mix_cue is the cue sheet of a mix with a tracklist (lines), and what it would
// have, which is a new one next to the file (with the same name) if it has
// none. The cue sheet is '' when it doesn't have to be written: it would be the
// same, or it's no tracklist of a mix without one.
fn mix_cue(mix MixFile, lines []TrackLine) !(string, string) {
	cue := if mix.cue_path != '' { mix.cue_path } else { mix.path.all_before_last('.') + '.cue' }
	existing := if os.exists(cue) { os.read_file(cue)! } else { '' }
	if existing == '' && lines.len == 0 {
		return '', ''
	}
	text := cue_with_tracks(existing, os.file_name(mix.path), CueMix{
		artist: mix.artist
		title:  mix.title
		date:   mix.date
		genre:  mix.genre
		urls:   mix.urls
	}, mix.duration, lines, time.utc().format_rfc3339()) or {
		return error('${cue}: ${err.msg()}')
	}
	// A cue sheet that would be the same isn't written (or read).
	if same_cue(existing, text) {
		return '', ''
	}

	return cue, text
}

// set_mix_row is what set_mix does to the database without a file to read.
fn set_mix_row(mut db Db, path string, loved ?bool, texts map[string]string, listened ?ListenChange) ! {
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
			'?1': if field == 'mix_duration' {
				vsql.new_double_precision_value(value.f64())
			} else {
				vsql.new_varchar_value(value)
			}
			'?2': vsql.new_varchar_value(path)
		})!
		// Genres that only the database has (see genre_tags_options) are
		// genres too.
		if field == 'genre' {
			mut genres := table_names(mut db, 'genres')!
			for genre in mix_genre_list(value) {
				add_name(mut db, 'genres', mut genres, genre)!
			}
		}
	}
	if change := listened {
		change.apply(mut db, path)!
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
// has labels. Each of them has addresses (urls).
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
	finish_sync(mut db, paths)!
}

// write_cues is rewrite_cues without what is calculated from the mixes after
// (see finish_sync), which the caller does.
fn write_cues(db_path string, paths []string, change CueChange) ! {
	write_cues_with(db_path, paths, change, false)!
}

// CueWrites is what write_cues_with did: how many cue sheets were written, and
// the mixes whose cue sheets couldn't be (each as "path: why").
struct CueWrites {
mut:
	written int
	failed  []string
}

// write_cues_with is write_cues, but with keep_going a cue sheet that can't be
// written (such as one of several files) is in failed rather than stopping it.
fn write_cues_with(db_path string, paths []string, change CueChange, keep_going bool) !CueWrites {
	mut writes := CueWrites{}
	if paths.len == 0 {
		return writes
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

	// Only the cue sheets change, not the audio files, so they are all written
	// and then read back together, without reading the audio files again.
	mut cues := []string{}
	for i, mix in mixes {
		cue, text := mix_cue(mix, tracklists[i]) or {
			if keep_going {
				writes.failed << '${mix.path}: ${err.msg()}'
				continue
			}
			return error('${mix.path}: ${err.msg()}')
		}
		if cue != '' {
			write_logged_file('cue', cue, text) or {
				if keep_going {
					writes.failed << '${mix.path}: ${err.msg()}'
					continue
				}
				return error('${mix.path}: ${err.msg()}')
			}
			cues << cue
		}
	}
	writes.written = cues.len
	if cues.len == 0 {
		return writes
	}
	stats := sync_with(db_path, [], SyncOptions{
		cues:       cues
		unfinished: true
		quiet:      true
	})!
	if stats.failed > 0 || stats.cues_skipped > 0 || stats.cues == 0 {
		return error('the cue sheets were written, but ${stats.failed + stats.cues_skipped} could not be read back, so the database has them as they were')
	}

	return writes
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
fn set_related(mut db Db, kind Kind, keys []string, urls ?[]string, labels ?[]string) ! {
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
		wanted := new_labels.map(label_without_parent(it).to_lower())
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
				if label_without_parent(label).to_lower() !in existing {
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
fn set_rows(mut db Db, kind Kind, keys []string, loved ?bool, notes ?string) ! {
	mut sets := map[string]vsql.Value{}
	if new_loved := loved {
		sets['loved'] = vsql.new_boolean_value(new_loved)
	}
	if new_notes := notes {
		sets['notes'] = vsql.new_varchar_value(new_notes)
	}
	for key in keys {
		where, values := data_row(kind, key)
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
// the conditions of a WHERE (with a ? for each value) and the values.
fn data_row(kind Kind, key string) ([]string, []vsql.Value) {
	return ['${kind.short(kind.key)} = ?'], [vsql.new_varchar_value(key)]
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
	// The genres that each mix that has the genre has after (see
	// mix_genre_list).
	mut genre_of := map[string]string{}
	{
		mut db := open_db(db_path)!
		defer {
			db.close()
		}

		for field in name_fields[kind.name] {
			for row in db.query('SELECT id, ${quoted_name(field)} FROM mixes_data ORDER BY path')! {
				// A name is without its case, and what has none is the one
				// without a name. A mix has several genres, and the one that
				// is renamed is given the new name among them.
				text := text_of(row.get(field.to_upper())!)
				if field == 'genre' {
					genres := mix_genre_list(text)
					if genres.any(it.to_lower() == name.to_lower()) {
						id := row.get_string('ID')!
						ids[field] << id
						genre_of[id] = join_genres(genres.map(if it.to_lower() == name.to_lower() {
							new_name
						} else {
							it
						}))
					}
				} else if text.trim_space().to_lower() == name.to_lower() {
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
	// The mixes that are set together have the same fields and the same
	// genres after.
	mut with_fields := map[string][]string{}
	for id, fields in fields_of {
		with_fields[fields.join(',') + '\n' + (genre_of[id] or { '' })] << id
	}
	for group, with in with_fields {
		fields := group.all_before('\n').split(',')
		genres := group.all_after('\n')
		set_mixes(db_path, with, fields.map(SetArg{file_prefix + it, if it == 'genre' {
			genres
		} else {
			new_name
		}}), options)!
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
	set_derived(mut db, none)!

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
fn rename_row(mut db Db, kind Kind, name string, new_name string) ! {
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

// EditedTracks are the tracks of a tracklist that is set that were edited (see
// edited_tracks).
struct EditedTracks {
mut:
	// renamed are the tracks (by their IDs) that are only in the mix, which
	// have the names of their lines now.
	renamed map[string]TrackLine
	// loved are the keys (see track_key) of the tracks that are loved because
	// the tracks that they were edited from are.
	loved []string
}

// edited_tracks finds the lines of a tracklist that is set for a mix (by its
// path) that edit the track that is at the same number now, which keep its
// love and its addresses (which are in its line for its cue sheet, as the
// text of a tracklist does not have them). Its labels are the ones of the
// line, as they are part of what is edited. A line edits the track
// when its artist, title or version is different, it's not a track that there
// is already, and the track isn't in another line (as then it moved). A track
// that only this mix has is renamed (see EditedTracks.rename), so it is the
// same track. One that other mixes have is left as it is for them, and the
// new track is loved if it was (see EditedTracks.love). A track whose artist
// or title isn't known (ID) isn't edited, as it's many tracks.
fn edited_tracks(db_path string, path string, mut lines []TrackLine) !EditedTracks {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	mut edited := EditedTracks{}
	mut was := []vsql.Row{}
	mut find := db.prepare('SELECT x.track_id, x.start_time, t.artist, t.title, t.version, t.loved FROM tracklists_data x JOIN tracks_data t ON t.id = x.track_id WHERE x.mix_path = ? ORDER BY x.track_number')!
	for row in find.query({
		'?1': vsql.new_varchar_value(path)
	})! {
		was << row
	}
	if was.len == 0 {
		return edited
	}
	ids := track_ids(mut db)!
	mut keys := map[string]bool{}
	for line in lines {
		keys[track_key(line.artist, line.title, line.version)] = true
	}
	mut others := db.prepare('SELECT COUNT(*) AS n FROM tracklists_data WHERE track_id = ? AND mix_path <> ?')!
	// Which track was at the place of each line, by lining them up (see
	// line_up_tracks), as lines can be added or removed before it.
	mut old_lines := []TrackLine{}
	for row in was {
		old_lines << TrackLine{
			artist: text_of(row.get('ARTIST')!)
			title:  text_of(row.get('TITLE')!)
			start:  row.get_f64('START_TIME')!
		}
	}
	places := line_up_tracks(lines, old_lines, true)
	mut new_keys := map[string]bool{}
	for i, mut line in lines {
		if i !in places || line.artist == '' || line.title == '' {
			continue
		}
		old := places[i]
		id := was[old].get_string('TRACK_ID')!
		artist := text_of(was[old].get('ARTIST')!)
		title := text_of(was[old].get('TITLE')!)
		old_key := track_key(artist, title, text_of(was[old].get('VERSION')!))
		key := track_key(line.artist, line.title, line.version)
		if artist == '' || title == '' || key == old_key || key in ids || old_key in keys
			|| key in new_keys {
			continue
		}
		new_keys[key] = true
		line.urls = read_urls(mut db, 'track_urls', id)!
		mut shared := false
		for row in others.query({
			'?1': vsql.new_varchar_value(id)
			'?2': vsql.new_varchar_value(path)
		})! {
			shared = row.get_int('N')! > 0
		}
		if !shared {
			edited.renamed[id] = line
		} else if is_loved(was[old].get('LOVED')!) {
			edited.loved << key
		}
	}

	return edited
}

// rename gives the tracks that are renamed their new names, before the cue
// sheet is read back, so that its lines are the same tracks.
fn (e EditedTracks) rename(db_path string) ! {
	if e.renamed.len == 0 {
		return
	}
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	mut update := db.prepare('UPDATE tracks_data SET artist = ?, title = ?, version = ?, ${modified} WHERE id = ?')!
	for id, line in e.renamed {
		update.query({
			'?1': vsql.new_varchar_value(line.artist)
			'?2': vsql.new_varchar_value(line.title)
			'?3': vsql.new_varchar_value(line.version)
			'?4': vsql.new_varchar_value(id)
		})!
	}
}

// love loves the new tracks of the ones that were edited that were loved,
// after the cue sheet is read back (which added them).
fn (e EditedTracks) love(db_path string) ! {
	if e.loved.len == 0 {
		return
	}
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	ids := track_ids(mut db)!
	mut update := db.prepare('UPDATE tracks_data SET loved = TRUE, ${modified} WHERE id = ?')!
	for key in e.loved {
		if id := ids[key] {
			update.query({
				'?1': vsql.new_varchar_value(id)
			})!
		}
	}
}

// clear_skips removes the mixes from the skips table (mix_id and reason), which
// is made by hand in the database to keep track of mixes to come back to. It
// isn't part of the app, so without the table there is nothing to remove.
fn clear_skips(mut db Db, ids []string) {
	mut remove := db.prepare('DELETE FROM skips WHERE mix_id = ?') or { return }
	for id in ids {
		remove.query({
			'?1': vsql.new_varchar_value(id)
		}) or { return }
	}
}

// parse_duration_seconds is the seconds of a duration that is written as
// H:MM:SS (or M:SS), or as a number of seconds. Nothing is 0.
fn parse_duration_seconds(text string) !f64 {
	if text == '' {
		return 0.0
	}
	if text.contains(':') {
		return parse_hms(text)!
	}
	if text.trim_left('0123456789.') != '' {
		return error('"${text}" is not a duration, it is H:MM:SS or seconds')
	}

	return text.f64()
}
