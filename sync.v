module main

import os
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
// force is set. Nothing is ever deleted, so a file that no longer exists stays
// in the database.
//
// It's done in two passes. The first is the audio files. The second is the cue
// sheets, which have to come after the audio files that they point to.
fn sync(db_path string, paths []string, force bool) !SyncStats {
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
	mut covers := cover_ids(mut db)!
	mut existing := db.prepare('SELECT id, modified_at, cue_path, track_count, duration, love FROM files WHERE path = ?')!
	mut delete := db.prepare('DELETE FROM files WHERE path = ?')!
	mut insert := db.prepare('INSERT INTO files (path, title, artist, album, album_artist,
		composer, genre, release_date, track, disc, comment, format, duration, bit_rate,
		sample_rate, channels, size, modified_at, content_group, id, cue_path, track_count,
		cover_id, love, track_total, disc_total)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)')!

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
		mut love := vsql.new_boolean_value(false)
		mut id := ''
		mut cue_path := vsql.new_null_value(.is_varchar)
		mut track_count := vsql.new_null_value(.is_integer)
		mut exists := false
		mut changed := true
		for row in existing.query({
			'?1': vsql.new_varchar_value(path)
		})! {
			exists = true
			id = row.get_string('ID')!
			cue_path = row.get('CUE_PATH')!
			track_count = row.get('TRACK_COUNT')!
			love = vsql.new_boolean_value(is_loved(row.get('LOVE')!))
			changed = row.get('MODIFIED_AT')!.int_value() != stat.mtime
		}
		if !changed && !force {
			stats.unchanged++
			continue
		}

		mut file := probe(path) or {
			eprintln('${progress} failed ${path}: ${err}')
			stats.failed++
			continue
		}
		file.size = i64(stat.size)
		file.modified_at = stat.mtime
		mut file_cover := ''
		if cover := read_cover(path) {
			file_cover = cover.id
			// A cover is kept whatever happens to the file.
			add_cover(mut db, mut covers, cover)!
		}

		db.query('START TRANSACTION')!
		delete.query({
			'?1': vsql.new_varchar_value(path)
		})!
		insert.query({
			'?1':  vsql.new_varchar_value(file.path)
			'?2':  tag_value(file.title)
			'?3':  tag_value(known_name(file.artist))
			'?4':  tag_value(file.album)
			'?5':  tag_value(file.album_artist)
			'?6':  tag_value(file.composer)
			'?7':  tag_value(file.genre)
			'?8':  tag_value(file.date)
			'?9':  tag_value(file.track)
			'?10': tag_value(file.disc)
			'?11': tag_value(file.comment)
			'?12': tag_value(file.format)
			'?13': vsql.new_double_precision_value(file.duration)
			'?14': vsql.new_integer_value(file.bit_rate)
			'?15': vsql.new_integer_value(file.sample_rate)
			'?16': vsql.new_integer_value(file.channels)
			'?17': vsql.new_bigint_value(file.size)
			'?18': vsql.new_bigint_value(file.modified_at)
			'?19': tag_value(file.grouping)
			'?20': vsql.new_varchar_value(if exists { id } else { new_id(mut ids) })
			'?21': cue_path
			'?22': track_count
			'?23': tag_value(file_cover)
			'?24': love
			'?25': tag_value(file.track_total)
			'?26': tag_value(file.disc_total)
		})!
		add_name(mut db, 'artists', mut artists, known_name(file.artist))!
		add_name(mut db, 'groupings', mut groupings, file.grouping)!
		add_name(mut db, 'genres', mut genres, file.genre.trim_space())!
		db.query('COMMIT')!

		if exists {
			stats.updated++
			println('${progress} updated ${path}')
		} else {
			stats.added++
			println('${progress} added ${path}')
		}
	}

	cues := find_cue_files(paths)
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
			if audio != '' {
				for row in existing.query({
					'?1': vsql.new_varchar_value(audio)
				})! {
					in_db = true
					duration = row.get_f64('DURATION')!
				}
			}
			if !in_db {
				reason := if audio == '' { 'does not exist' } else { 'is not in the database' }
				eprintln('${progress} skipped ${cue}: ${cue_file.name} ${reason}')
				stats.cues_skipped++
				continue
			}

			// The tracks are added first, as they are kept whatever happens to
			// the tracklist.
			names := cue_file.tracks.map(track_name(it.artist, it.title))
			mut cue_track_ids := []string{}
			for name in names {
				cue_track_ids << add_track(mut db, mut tracks, name)!
			}

			db.query('START TRANSACTION')!
			load_cue(mut db, audio, duration, cue, cue_file.tracks, cue_track_ids, names.map(it.notes)) or {
				db.query('ROLLBACK')!
				eprintln('${progress} failed ${cue}: ${err}')
				stats.failed++
				continue
			}
			db.query('COMMIT')!
			for name in names {
				add_name(mut db, 'artists', mut artists, name.artist)!
			}
			stats.cues++
			stats.tracks += cue_file.tracks.len
			println('${progress} cue ${cue} (${cue_file.tracks.len} tracks)')
		}
	}

	set_track_mix_counts(mut db)!
	set_artist_counts(mut db)!
	set_grouping_counts(mut db)!
	set_grouping_covers(mut db)!

	// A sync replaces the rows of the files and tracks that it reads, which
	// leaves pages that are no longer needed. This makes the file small again.
	db.query('VACUUM')!

	return stats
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
// the tracks (of the tracks table) and notes are their notes, in the same order.
fn load_cue(mut db vsql.Connection, audio string, duration f64, cue string, tracks []CueTrack, ids []string, notes []string) ! {
	mut set_cue := db.prepare('UPDATE files SET cue_path = ?, track_count = ? WHERE path = ?')!
	set_cue.query({
		'?1': vsql.new_varchar_value(cue)
		'?2': vsql.new_integer_value(tracks.len)
		'?3': vsql.new_varchar_value(audio)
	})!

	// The tracks that are loved stay loved, by where they are in the tracklist.
	mut loved := map[int]bool{}
	mut find_loved := db.prepare('SELECT track, love FROM tracklists WHERE path = ?')!
	for row in find_loved.query({
		'?1': vsql.new_varchar_value(audio)
	})! {
		loved[row.get_int('TRACK')!] = is_loved(row.get('LOVE')!)
	}

	mut delete := db.prepare('DELETE FROM tracklists WHERE path = ?')!
	delete.query({
		'?1': vsql.new_varchar_value(audio)
	})!

	lengths := track_lengths(tracks.map(it.start), duration)
	mut insert := db.prepare('INSERT INTO tracklists (path, track, track_id, start_seconds,
		length_seconds, notes, love) VALUES (?, ?, ?, ?, ?, ?, ?)')!
	for i, track in tracks {
		insert.query({
			'?1': vsql.new_varchar_value(audio)
			// The tracks are numbered from 1 in the order of the cue sheet,
			// whatever their numbers are in it.
			'?2': vsql.new_integer_value(i + 1)
			'?3': vsql.new_varchar_value(ids[i])
			'?4': vsql.new_double_precision_value(track.start)
			'?5': vsql.new_double_precision_value(lengths[i])
			'?6': tag_value(notes[i])
			'?7': vsql.new_boolean_value(loved[i + 1])
		})!
	}
}

// tag_value is NULL for a tag that the file doesn't have.
fn tag_value(s string) vsql.Value {
	if s == '' {
		return vsql.new_null_value(.is_varchar)
	}

	return vsql.new_varchar_value(s)
}
