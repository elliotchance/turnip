module main

import os
import time
import elliotchance.vsql.vsql

const audio_extensions = ['.mp3', '.flac', '.m4a', '.m4b', '.aac', '.ogg', '.oga', '.opus', '.wav',
	'.aif', '.aiff', '.wma', '.ape', '.wv', '.mka']

struct SyncStats {
mut:
	added     int
	updated   int
	unchanged int
	failed    int
	// cues is the cue sheets that were loaded, with tracks in all. A cue sheet
	// is skipped when its audio file doesn't exist or isn't in the database.
	cues         int
	tracks       int
	cues_skipped int
	// cues_unchanged is the cue sheets that weren't loaded as they haven't
	// changed since they were (see cue_modified_time).
	cues_unchanged int
	// removed is the mixes that were removed as their files don't exist.
	removed int
	// changed is the files that were added or updated.
	changed []string
}

fn is_cue_file(path string) bool {
	return os.file_ext(path).to_lower() == '.cue'
}

fn is_audio_file(path string) bool {
	return os.file_ext(path).to_lower() in audio_extensions
}

// find_audio_files returns the absolute path of every audio file in paths, where
// each can be a file or a directory (that's searched recursively).
fn find_audio_files(paths []string) ![]string {
	mut seen := map[string]bool{}
	mut files := []string{}
	for path in paths {
		if !os.exists(path) {
			return error('${path} does not exist')
		}

		real := os.real_path(path)
		mut found := []string{}
		if os.is_dir(real) {
			// Hidden files include the "._" files macOS leaves on other file
			// systems, which have an audio extension but aren't audio.
			found = os.walk_ext(real, '').filter(is_audio_file(it))
		} else if is_audio_file(real) {
			found = [real]
		} else if is_cue_file(real) {
			// See find_cue_files.
			continue
		} else {
			return error('${path} is not an audio file')
		}

		for file in found {
			if !seen[file] {
				seen[file] = true
				files << file
			}
		}
	}
	files.sort()

	return files
}

// find_cue_files returns the absolute path of every cue sheet in paths, where
// each can be a cue sheet or a directory (that's searched recursively).
fn find_cue_files(paths []string) []string {
	mut seen := map[string]bool{}
	mut files := []string{}
	for path in paths {
		real := os.real_path(path)
		found := if os.is_dir(real) {
			os.walk_ext(real, '').filter(is_cue_file(it))
		} else if is_cue_file(real) {
			[real]
		} else {
			[]string{}
		}
		for file in found {
			if !seen[file] {
				seen[file] = true
				files << file
			}
		}
	}
	files.sort()

	return files
}

// sync adds or updates every audio file in paths to the database. A file is
// only read again if its modified time has changed since the last sync, unless
// force is set. Nothing is deleted, so a file that no longer exists stays
// in the database, unless the sync removes them (see SyncOptions.remove).
//
// It's done in two passes. The first is the audio files. The second is the cue
// sheets, which have to come after the audio files that they point to.
fn sync(db_path string, paths []string, force bool) !SyncStats {
	return sync_with(db_path, paths, SyncOptions{ force: force })
}

// SyncOptions is how a sync is done.
struct SyncOptions {
	// force reads every file again, even if it has not been modified.
	force bool
	// loved is if a file is loved from now, by its path, and listened is when
	// a file was listened to. They are set with the file, so that they are not
	// if the file can't be read.
	loved    map[string]bool
	listened map[string]string
	// texts are the fields of db_text_fields that are set, by the path and
	// then the field.
	texts map[string]map[string]string
	// cues are more cue sheets to read, after the ones in the paths.
	cues []string
	// unfinished leaves out what is done once after the files (see
	// finish_sync), for several syncs that are finished together.
	unfinished bool
	// remove removes the mixes in the paths whose files don't exist (see
	// remove_mixes).
	remove bool
	// dry_run only shows what would be done, and changes nothing.
	dry_run bool
	// quiet doesn't print each file that is read, for a sync that is part of
	// something else (such as setting the fields of a mix, see set_mix), which
	// says what it did itself. What goes wrong is still printed.
	quiet bool
}

// say prints what a sync did, unless it's quiet.
fn (o SyncOptions) say(s string) {
	if !o.quiet {
		println(s)
	}
}

// finish_sync is what a sync does after its files: everything that is
// calculated from them is calculated again. paths are the mixes (by their
// files) that were changed, when only they were (such as by setting their
// fields), which are the only ones that it's calculated of. none is every mix.
fn finish_sync(mut db Db, paths ?[]string) ! {
	write_fields(mut db)!
	set_derived(mut db, paths)!
	write_cover_files(mut db, paths)!

	// A sync replaces the rows of the files and tracks that it reads, which
	// leaves pages that are no longer needed. This makes the file small again.
	// A few mixes leave few of them, which the next sync of everything gets.
	if paths == none {
		db.query('VACUUM')!
	}
}

// sync_with is sync with options. What is changed of a file is changed
// together or not at all: a file that can't be read is left as it was in the
// database.
fn sync_with(db_path string, paths []string, options SyncOptions) !SyncStats {
	force := options.force
	// Find the files first, so a bad path fails before anything is changed.
	files := find_audio_files(paths)!

	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	mut ids := file_ids(mut db)!
	mut artists := table_names(mut db, 'artists')!
	mut groupings := table_names(mut db, 'groupings')!
	mut genres := table_names(mut db, 'genres')!
	mut tracks := track_ids(mut db)!
	mut used_track_ids := used_ids(tracks)
	mut covers := cover_ids(mut db)!
	mut existing := db.prepare('SELECT id, audio_modified_time, cue_path, cue_modified_time, duration, loved, name, episode, location, added_time, artist, title, "DATE", genre, mix_full_title, mix_artist, mix_date, mix_genre, mix_source, mix_duration FROM mixes_data WHERE path = ?')!
	mut count_tracks := db.prepare('SELECT COUNT(*) AS n FROM tracklists_data WHERE mix_path = ?')!
	rules := label_rules(mut db)!
	genre_mode := genre_tags(mut db)!
	mut delete := db.prepare('DELETE FROM mixes_data WHERE path = ?')!
	// The page of its tracklist is only read when the mix is read again, as
	// it's large.
	mut kept_page := db.prepare('SELECT page_cache, page_cache_time FROM mixes_data WHERE path = ?')!
	mut keep_page := db.prepare('UPDATE mixes_data SET page_cache = ?, page_cache_time = ? WHERE path = ?')!
	mut insert := db.prepare('INSERT INTO mixes_data (path, title, artist, album, album_artist,
		composer, genre, "DATE", track_number, disc_number, comment, format, duration, bit_rate,
		sample_rate, channels, size, audio_modified_time, "GROUPING", id, cue_path,
		cover_id, loved, track_total, disc_total, cover_format, cover_size, cover_width,
		cover_height, episode, location, name, mix_full_title, mix_artist, mix_date, mix_genre,
		mix_source, mix_duration)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?,
		?, ?, ?, ?, ?, ?, ?, ?, ?)')!

	mut stats := SyncStats{}
	for i, path in files {
		progress := '[${i + 1}/${files.len}]'
		stat := os.stat(path) or {
			eprintln('${progress} failed ${path}: ${err}')
			stats.failed++
			continue
		}

		// A file keeps its ID, its cue sheet, its tracks and its love when it's
		// read again.
		mut loved := vsql.new_boolean_value(false)
		mut name := ''
		mut episode := vsql.new_varchar_value('')
		mut location := vsql.new_varchar_value('')
		mut id := ''
		mut cue_path := vsql.new_varchar_value('')
		mut exists := false
		mut added_time := vsql.Value{}
		mut db_genre := ''
		mut info := MixInfo{}
		mut changed := true
		for row in existing.query({
			'?1': vsql.new_varchar_value(path)
		})! {
			exists = true
			added_time = row.get('ADDED_TIME')!
			id = row.get_string('ID')!
			cue_path = row.get('CUE_PATH')!
			loved = vsql.new_boolean_value(is_loved(row.get('LOVED')!))
			name = row.get_string('NAME')!
			episode = row.get('EPISODE')!
			location = row.get('LOCATION')!
			db_genre = row.get_string('GENRE')!
			info = MixInfo{
				full_title: row.get_string('MIX_FULL_TITLE')!
				artist:     row.get_string('MIX_ARTIST')!
				date:       row.get_string('MIX_DATE')!
				genre:      row.get_string('MIX_GENRE')!
				source:     row.get_string('MIX_SOURCE')!
				duration:   row.get_f64('MIX_DURATION')!
			}
			changed = row.get('AUDIO_MODIFIED_TIME')!.int_value() != stat.mtime
		}
		if path in options.loved {
			loved = vsql.new_boolean_value(options.loved[path])
		}
		texts := (options.texts[path] or { map[string]string{} }).clone()
		if value := texts['name'] {
			name = value
		}
		if value := texts['episode'] {
			episode = vsql.new_varchar_value(value)
		}
		if value := texts['location'] {
			location = vsql.new_varchar_value(value)
		}
		if !changed && !force {
			stats.unchanged++
			continue
		}
		if options.dry_run {
			if exists {
				stats.updated++
				options.say('${progress} would update ${path}')
			} else {
				stats.added++
				options.say('${progress} would add ${path}')
			}
			continue
		}

		mut file := probe(path) or {
			eprintln('${progress} failed ${path}: ${err}')
			stats.failed++
			continue
		}
		file.size = i64(stat.size)
		file.modified_time = stat.mtime
		// The genres that were set are the ones that it has, as the file can
		// have fewer of them (see genre_tags_options).
		file.genre = texts['genre'] or {
			synced_genre(genre_mode, file.genre, if exists { db_genre } else { none })
		}
		// A mix that is new has what its file has, until it's imported.
		if !exists {
			info = MixInfo{
				artist:   known_name(file.artist)
				date:     sync_date(file.date, file.title, file.path)
				genre:    file.genre
				source:   file.grouping
				duration: file.duration
			}
		}
		info.set_texts(texts)
		mut file_cover := ''
		if cover := read_cover(path) {
			file_cover = cover.id
			file.cover_size = cover_art_size(path)
			// A cover is kept whatever happens to the file.
			add_cover(mut db, mut covers, cover)!
		}

		db.query('START TRANSACTION')!
		mut pages := []vsql.Row{}
		if exists {
			for row in kept_page.query({
				'?1': vsql.new_varchar_value(path)
			})! {
				pages << row
			}
		}
		delete.query({
			'?1': vsql.new_varchar_value(path)
		})!
		insert.query({
			'?1':  vsql.new_varchar_value(file.path)
			'?2':  vsql.new_varchar_value(file.title)
			'?3':  vsql.new_varchar_value(known_name(file.artist))
			'?4':  vsql.new_varchar_value(file.album)
			'?5':  vsql.new_varchar_value(file.album_artist)
			'?6':  vsql.new_varchar_value(file.composer)
			'?7':  vsql.new_varchar_value(file.genre)
			'?8':  vsql.new_varchar_value(sync_date(file.date, file.title, file.path))
			'?9':  number_value(file.track)
			'?10': number_value(file.disc)
			'?11': vsql.new_varchar_value(file.comment)
			'?12': vsql.new_varchar_value(file.format)
			'?13': vsql.new_double_precision_value(file.duration)
			'?14': vsql.new_integer_value(file.bit_rate)
			'?15': vsql.new_integer_value(file.sample_rate)
			'?16': vsql.new_integer_value(file.channels)
			'?17': vsql.new_bigint_value(file.size)
			'?18': vsql.new_bigint_value(file.modified_time)
			'?19': vsql.new_varchar_value(file.grouping)
			'?20': vsql.new_varchar_value(if exists { id } else { new_id(mix_id_prefix, mut ids) })
			'?21': cue_path
			'?22': vsql.new_varchar_value(file_cover)
			'?23': loved
			'?24': number_value(file.track_total)
			'?25': number_value(file.disc_total)
			'?26': vsql.new_varchar_value(if file_cover == '' { '' } else { file.cover_format })
			'?27': cover_number(file_cover, file.cover_size)
			'?28': cover_number(file_cover, file.cover_width)
			'?29': cover_number(file_cover, file.cover_height)
			'?30': episode
			'?31': location
			// A mix without a name has its title without a date.
			'?32': vsql.new_varchar_value(if name.trim_space() == '' {
				title_without_date(file.title)
			} else {
				name
			})
			'?33': vsql.new_varchar_value(info.full_title)
			'?34': vsql.new_varchar_value(info.artist)
			'?35': vsql.new_varchar_value(info.date)
			'?36': vsql.new_varchar_value(info.genre)
			'?37': vsql.new_varchar_value(info.source)
			'?38': vsql.new_double_precision_value(info.duration)
		})!
		// It keeps the page of its tracklist.
		for row in pages {
			keep_page.query({
				'?1': row.get('PAGE_CACHE')!
				'?2': row.get('PAGE_CACHE_TIME')!
				'?3': vsql.new_varchar_value(file.path)
			})!
		}
		// It was added when it was first added.
		if exists {
			mut keep := db.prepare('UPDATE mixes_data SET added_time = ? WHERE path = ?')!
			keep.query({
				'?1': added_time
				'?2': vsql.new_varchar_value(file.path)
			})!
		}
		add_name(mut db, 'artists', mut artists, known_name(file.artist))!
		add_name(mut db, 'artists', mut artists, known_name(file.album_artist))!
		add_name(mut db, 'groupings', mut groupings, file.grouping.trim_space())!
		for genre in mix_genre_list(file.genre) {
			add_name(mut db, 'genres', mut genres, genre)!
		}
		if path in options.listened {
			mut listen := db.prepare('INSERT INTO listened (path, listened_time) VALUES (?, ?)')!
			listen.query({
				'?1': vsql.new_varchar_value(path)
				'?2': listened_value(options.listened[path])!
			})!
		}
		db.query('COMMIT')!

		stats.changed << file.path
		if exists {
			stats.updated++
			options.say('${progress} updated ${path}')
		} else {
			stats.added++
			options.say('${progress} added ${path}')
		}
	}

	if options.remove {
		gone := gone_mixes(mut db, paths)!
		for i, path in gone {
			options.say('[${i + 1}/${gone.len}] ${if options.dry_run {
				'would remove'
			} else {
				'removed'
			}} ${path}')
		}
		if !options.dry_run {
			remove_mixes(mut db, gone)!
		}
		stats.removed = gone.len
	}

	// The audio files that a dry run would have added.
	mut adding := map[string]bool{}
	if options.dry_run {
		for file in files {
			adding[file] = true
		}
	}
	mut cues := find_cue_files(paths)
	for cue in options.cues {
		if cue !in cues {
			cues << cue
		}
	}
	for i, cue in cues {
		progress := '[${i + 1}/${cues.len}]'
		cue_files := read_cue(cue) or {
			eprintln('${progress} failed ${cue}: ${err}')
			stats.failed++
			continue
		}
		for cue_file in cue_files {
			audio := cue_audio_path(cue, cue_file.name)
			mut in_db := false
			mut duration := 0.0
			mut mix := CueMix{}
			mut was_cue := ''
			mut was_time := i64(0)
			if audio != '' {
				for row in existing.query({
					'?1': vsql.new_varchar_value(audio)
				})! {
					in_db = true
					was_cue = row.get_string('CUE_PATH')!
					was_time = row.get('CUE_MODIFIED_TIME')!.int_value()
					duration = row.get_f64('DURATION')!
					mix = CueMix{
						artist: row.get_string('ARTIST')!
						title:  row.get_string('TITLE')!
						date:   row.get_string('DATE')!
						genre:  row.get_string('GENRE')!
					}
				}
			}
			if !in_db && audio in adding {
				stats.cues++
				stats.tracks += cue_file.tracks.len
				options.say('${progress} would read cue ${cue} (${cue_file.tracks.len} tracks)')
				continue
			}
			if !in_db {
				reason := if audio == '' { 'does not exist' } else { 'is not in the database' }
				eprintln('${progress} skipped ${cue}: ${cue_file.name} ${reason}')
				stats.cues_skipped++
				continue
			}

			// A cue sheet that is as it was when it was loaded for this mix is
			// skipped, unless it's one that is read whatever it is.
			if !force && cue !in options.cues && was_cue == cue && was_time != 0
				&& was_time == cue_modified_time(cue) {
				stats.cues_unchanged++
				continue
			}

			if options.dry_run {
				stats.cues++
				stats.tracks += cue_file.tracks.len
				options.say('${progress} would read cue ${cue} (${cue_file.tracks.len} tracks)')
				continue
			}

			// The tracks are added first, as they are kept whatever happens to
			// the tracklist.
			// The label and the comment are in the title, or else their REM.
			mut names := cue_file.tracks.map(fn (track CueTrack) TrackName {
				name := track_name(track.artist, track.title)
				return TrackName{
					...name
					label: if name.label != '' { name.label } else { track.label.trim_space() }
					// (A comment of several lines is on one in the title.)
					notes: if name.notes != ''
						&& name.notes != cue_value_lines(track.comment).join(' ') {
						name.notes
					} else {
						track.comment.trim_space()
					}
				}
			})
			// A label that is a comment (see LabelRules) is the comment, which
			// the cue sheet is written with first.
			mut moved := false
			for mut name in names {
				label, notes, was_moved := rules.split(name.label, name.notes)
				if was_moved {
					name = TrackName{
						...name
						label: label
						notes: notes
					}
					moved = true
				}
			}
			// (A cue sheet of several files can't be written.)
			if moved && cue_files.len == 1 {
				rewrite_comments(cue, cue_file, names, mix, duration) or {
					eprintln('${progress} could not write ${cue}: ${err}')
				}
			}
			mut cue_track_ids := []string{}
			for name in names {
				cue_track_ids << add_track(mut db, mut tracks, mut used_track_ids, name)!
			}

			// A tracklist of another number of tracks is a new one.
			mut before := 0
			for row in count_tracks.query({
				'?1': vsql.new_varchar_value(audio)
			})! {
				before = row.get_int('N')!
			}
			replaces := cue_file.generated || before != cue_file.tracks.len

			// (After it's written, if it is.)
			modified_time := cue_modified_time(cue)
			db.query('START TRANSACTION')!
			load_cue(mut db, audio, duration, cue, modified_time, cue_file.tracks, cue_track_ids, names) or {
				db.query('ROLLBACK')!
				eprintln('${progress} failed ${cue}: ${err}')
				stats.failed++
				continue
			}
			db.query('COMMIT')!
			for name in names {
				add_name(mut db, 'artists', mut artists, name.artist)!
			}
			// A cue sheet that turnip wrote, or a new tracklist, is all that the
			// mix and its tracks have: their labels and their addresses are the
			// ones it has (see set_related), which are none where it has none.
			// Otherwise they are what the database has.
			if replaces {
				for row in existing.query({
					'?1': vsql.new_varchar_value(audio)
				})! {
					set_related(mut db, mixes_kind, [row.get_string('ID')!], cue_file.urls,
						none)!
				}
				for i, track in cue_file.tracks {
					set_related(mut db, tracks_kind, [cue_track_ids[i]], track.urls,
						split_labels(names[i].label))!
				}
			}
			stats.cues++
			stats.tracks += cue_file.tracks.len
			options.say('${progress} cue ${cue} (${cue_file.tracks.len} tracks)')
		}
	}

	if !options.unfinished && !options.dry_run {
		options.say('finishing: calculating the tracklists and counting the views')
		finish_sync(mut db, none)!
		// What the views of the app have is what they have now.
		count_view_rows(mut db)!
	}

	return stats
}

// rewrite_comments writes a cue sheet with the labels and the comments of its
// tracks (names, see LabelRules) as they are read. The rest of it is as it was,
// but as turnip writes a cue sheet (see cue_with_tracks), with what it has of
// the mix from its tags (mix).
fn rewrite_comments(cue string, cue_file CueFile, names []TrackName, mix CueMix, duration f64) ! {
	mut lines := []TrackLine{}
	for i, track in cue_file.tracks {
		lines << TrackLine{
			start:   if track.estimated { -1 } else { track.start }
			artist:  names[i].artist
			title:   names[i].title
			version: names[i].version
			label:   names[i].label
			comment: names[i].notes
			urls:    track.urls
		}
	}
	text := cue_with_tracks(os.read_file(cue)!, cue_file.name, CueMix{
		...mix
		urls: cue_file.urls
	}, duration, lines, time.utc().format_rfc3339())!
	write_logged_file('cue', cue, text)!
}

// cue_modified_time is the modified time of a cue sheet (in seconds), which is
// how a sync knows that it has changed since it was loaded. It's 0 for one that
// can't be read, which is never skipped.
fn cue_modified_time(cue string) i64 {
	stat := os.stat(cue) or { return 0 }
	return stat.mtime
}

// cue_audio_path returns the absolute path of the audio file that a cue sheet
// points to, or an empty string if it doesn't exist.
fn cue_audio_path(cue string, name string) string {
	dir := os.dir(cue)
	// The name is relative to the cue sheet. But it can also be a path from
	// where the cue sheet was made (with either separator), and then the audio
	// file is expected to be next to the cue sheet.
	normalized := name.replace('\\', '/')
	for candidate in [normalized, os.file_name(normalized)] {
		path := if os.is_abs_path(candidate) { candidate } else { os.join_path(dir, candidate) }
		if os.is_file(path) {
			return os.real_path(path)
		}
	}

	return ''
}

// load_cue sets the cue sheet of an audio file and replaces its tracklist. The
// duration of the audio file is for the length of the last track, and ids are
// the tracks (of the tracks table) and names are what their titles are split
// into (with the label and the comment of each), in the same order.
fn load_cue(mut db Db, audio string, duration f64, cue string, cue_time i64, tracks []CueTrack, ids []string, names []TrackName) ! {
	mut set_cue := db.prepare('UPDATE mixes_data SET cue_path = ?, cue_modified_time = ?, ${modified} WHERE path = ?')!
	set_cue.query({
		'?1': vsql.new_varchar_value(cue)
		'?2': vsql.new_bigint_value(cue_time)
		'?3': vsql.new_varchar_value(audio)
	})!

	// The tracks keep when they were added, by where they are in the
	// tracklist. One that is the same as it was keeps when it was changed too,
	// as the cue sheet is read on every sync.
	mut times := map[int][]vsql.Value{}
	mut was := map[int]string{}
	mut find_times := db.prepare('SELECT track_number, added_time, modified_time, track_id,
		start_time, duration, notes, label, estimated FROM tracklists_data WHERE mix_path = ?')!
	for row in find_times.query({
		'?1': vsql.new_varchar_value(audio)
	})! {
		number := row.get_int('TRACK_NUMBER')!
		times[number] = [row.get('ADDED_TIME')!, row.get('MODIFIED_TIME')!]
		was[number] = ['TRACK_ID', 'START_TIME', 'DURATION', 'NOTES', 'LABEL', 'ESTIMATED'].map(text_of(row.get(it)!)).join('\x01')
	}

	mut delete := db.prepare('DELETE FROM tracklists_data WHERE mix_path = ?')!
	delete.query({
		'?1': vsql.new_varchar_value(audio)
	})!

	// A track without a time has one that is estimated, as does one that the
	// cue sheet says is.
	starts, estimated := estimate_starts(tracks.map(it.start), duration)
	lengths := track_lengths(starts, duration)
	mut insert := db.prepare('INSERT INTO tracklists_data (mix_path, track_number, track_id, start_time,
		duration, notes, label, estimated) VALUES (?, ?, ?, ?, ?, ?, ?, ?)')!
	for i, track in tracks {
		insert.query({
			'?1': vsql.new_varchar_value(audio)
			// The tracks are numbered from 1 in the order of the cue sheet,
			// whatever their numbers are in it.
			'?2': vsql.new_integer_value(i + 1)
			'?3': vsql.new_varchar_value(ids[i])
			'?4': vsql.new_double_precision_value(starts[i])
			'?5': vsql.new_double_precision_value(lengths[i])
			'?6': vsql.new_varchar_value(names[i].notes)
			'?7': vsql.new_varchar_value(names[i].label)
			'?8': vsql.new_boolean_value(estimated[i] || track.estimated)
		})!
	}
	if times.len == 0 {
		return
	}

	mut keep := db.prepare('UPDATE tracklists_data SET added_time = ?, modified_time = ?
		WHERE mix_path = ? AND track_number = ?')!
	for row in find_times.query({
		'?1': vsql.new_varchar_value(audio)
	})! {
		number := row.get_int('TRACK_NUMBER')!
		old := times[number] or { continue }
		now := ['TRACK_ID', 'START_TIME', 'DURATION', 'NOTES', 'LABEL', 'ESTIMATED'].map(text_of(row.get(it)!)).join('\x01')
		keep.query({
			'?1': old[0]
			'?2': if now == was[number] { old[1] } else { row.get('MODIFIED_TIME')! }
			'?3': vsql.new_varchar_value(audio)
			'?4': vsql.new_integer_value(number)
		})!
	}
}

// number_value is the number of a tag such as a track number, which is 0 for a
// tag that the file doesn't have or that isn't a number.
fn number_value(s string) vsql.Value {
	if s == '' || !s.bytes().all(it.is_digit()) || s.len > 9 {
		return vsql.new_integer_value(0)
	}

	return vsql.new_integer_value(s.int())
}

// cover_number is a number of the cover art of a file, which is 0 for a file
// that has no cover.
fn cover_number(cover string, n int) vsql.Value {
	if cover == '' {
		return vsql.new_integer_value(0)
	}

	return vsql.new_integer_value(n)
}

// gone_mixes are the paths of the mixes that are in paths (a file, or in a
// directory) whose files don't exist, in their order. A mix that isn't in
// them isn't one, as its file may be somewhere that isn't there now (such as
// a drive that isn't plugged in).
fn gone_mixes(mut db Db, paths []string) ![]string {
	dirs := paths.map(os.real_path(it).trim_right('/'))
	mut gone := []string{}
	for row in db.query('SELECT path FROM mixes_data ORDER BY path')! {
		path := row.get_string('PATH')!
		if dirs.any(path == it || path.starts_with(it + '/')) && !os.exists(path) {
			gone << path
		}
	}

	return gone
}

// remove_mixes removes mixes by their paths, with everything that is of them:
// their tracklists, their listens and their addresses. Their files are not
// touched, so a sync of a file that still exists adds it again (with a new ID).
// The tracks, the artists and the other names stay.
fn remove_mixes(mut db Db, paths []string) ! {
	if paths.len == 0 {
		return
	}
	mut find := db.prepare('SELECT id FROM mixes_data WHERE path = ?')!
	mut urls := db.prepare('DELETE FROM mix_urls WHERE mix_id = ?')!
	mut deletes := ['mixes_data WHERE path = ?', 'tracklists_data WHERE mix_path = ?',
		'listened WHERE path = ?'].map(db.prepare('DELETE FROM ${it}')!)
	db.query('START TRANSACTION')!
	for path in paths {
		value := vsql.new_varchar_value(path)
		for row in find.query({
			'?1': value
		})! {
			urls.query({
				'?1': row.get('ID')!
			})!
		}
		for mut delete in deletes {
			delete.query({
				'?1': value
			})!
		}
	}
	db.query('COMMIT')!
}

// sync_date is the date of a mix that a sync gives it, from the date of its
// file, its title and where it is, in order:
//
// 1. The date of the file, if it's a day (YYYY-MM-DD).
// 2. A day in the title (see last_day).
// 3. A day in where the file is (see last_day).
// 4. The date of the file, which is a year or a month, or nothing.
fn sync_date(file_date string, title string, path string) string {
	date := file_date.trim_space()
	if is_day(date) {
		return date
	}
	for text in [title, path] {
		if day := last_day(text) {
			return day
		}
	}

	return date
}

// last_day is the day that is the furthest right in text (as YYYY-MM-DD, or
// with a "." or "/" between the numbers), as YYYY-MM-DD. It's not part of a
// longer number, and it's a real day.
fn last_day(text string) ?string {
	i := last_day_index(text)?

	return text[i..i + 10].replace(text[i + 4..i + 5], '-')
}

// last_day_index is where the day of last_day starts in text.
fn last_day_index(text string) ?int {
	for i := text.len - 10; i >= 0; i-- {
		if (i > 0 && text[i - 1].is_digit()) || (i + 10 < text.len && text[i + 10].is_digit()) {
			continue
		}
		candidate := text[i..i + 10]
		if is_title_date(candidate) && is_day(candidate.replace(candidate[4..5], '-')) {
			return i
		}
	}

	return none
}

// is_day is if text is a real day as YYYY-MM-DD.
fn is_day(text string) bool {
	return is_iso_date(text) && text[5..7].int() in [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
		&& text[8..].int() >= 1 && text[8..].int() <= 31
}

// MixInfo is what a mix is as it was imported (see mix_columns), which its
// file doesn't have to say.
struct MixInfo {
mut:
	full_title string
	artist     string
	date       string
	genre      string
	source     string
	duration   f64
}

// set_texts is the info with what is set (by the columns of mix_columns).
fn (mut info MixInfo) set_texts(texts map[string]string) {
	if value := texts['mix_full_title'] {
		info.full_title = value
	}
	if value := texts['mix_artist'] {
		info.artist = value
	}
	if value := texts['mix_date'] {
		info.date = value
	}
	if value := texts['mix_genre'] {
		info.genre = value
	}
	if value := texts['mix_source'] {
		info.source = value
	}
	if value := texts['mix_duration'] {
		info.duration = value.f64()
	}
}
